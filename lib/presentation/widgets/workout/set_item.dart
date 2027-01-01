part of 'workout_detail.dart';

const _dismissThreshold = .5;

/// A dismissible interactive widget that represent a single exercise set.
/// Allows to store and update the measurements of the set.
class _ExerciseSetItem extends StatefulWidget {
  final int index;

  /// What the set shows: its place among the exercise's plain sets, which a
  /// warm-up, drop or failure set before it does not take (#151).
  final int number;
  final ExerciseSet set;

  /// The set and the drops hanging off it (#614), [set] among them: alone,
  /// for a set with no drops. The first is the one that carries the number.
  final List<ExerciseSet> effort;

  /// Adds a drop to [effort], from the number's popup; null where sets are
  /// only shown.
  final void Function(WorkoutExercise, ExerciseSet)? onAddDrop;
  final WorkoutExercise exercise;
  final void Function(WorkoutExercise, ExerciseSet) onRemoveSet;
  final void Function(WorkoutExercise, ExerciseSet)? onSetDone;
  final bool isLocked;
  final Map<String, dynamic>? previousValue;

  /// Whether the Previous cell is there at all: not for someone else's sets
  /// (#591), which this account's last time says nothing of.
  final bool showsPrevious;
  final void Function(ExerciseSet, SetType)? onSetType;

  /// Rates the set from its number's popup (#234); null where sets are not
  /// rated.
  final void Function(ExerciseSet, double?)? onSetRpe;

  /// Says which sides the set did (#624), from its number's popup; null where
  /// sets are only shown.
  final void Function(ExerciseSet, SetSides)? onSetSides;

  /// Sets what the set aims for (#173), from its number's popup; only in a
  /// template's editor, where sets are planned rather than logged.
  final void Function(ExerciseSet, SetTarget?)? onSetTarget;

  const new({
    required this.set,
    required this.index,
    required this.number,
    required this.effort,
    this.onAddDrop,
    this.onSetType,
    this.onSetRpe,
    this.onSetSides,
    this.onSetTarget,
    required this.exercise,
    required this.onRemoveSet,
    this.onSetDone,
    required this.isLocked,
    this.previousValue,
    required this.showsPrevious,
  });

  @override
  State<_ExerciseSetItem> createState() => _ExerciseSetItemState();
}

class _ExerciseSetItemState extends State<_ExerciseSetItem>
    with HasHaptic<_ExerciseSetItem>, AfterLayoutMixin<_ExerciseSetItem> {
  ExerciseSet get set => widget.set;

  WorkoutExercise get exercise => widget.exercise;

  final _weightFocus = FocusNode();
  final _repsFocus = FocusNode();
  final _durationFocus = FocusNode();
  final _distanceFocus = FocusNode();
  final _weightController = TextEditingController();
  final _repsController = TextEditingController();
  final _durationController = TextEditingController();
  final _distanceController = TextEditingController();
  final _hasWeightError = ValueNotifier<bool>(false);
  final _hasDistanceError = ValueNotifier<bool>(false);
  final _hasDurationError = ValueNotifier<bool>(false);
  final _hasRepsError = ValueNotifier<bool>(false);
  final _hasCrossedDismissThreshold = ValueNotifier<bool>(false);
  bool _hasBuzzedOnDismiss = false;

  late L l;
  late Workouts workouts;

  /// Per-exercise unit override for this set's exercise, or null to fall back to
  /// the global weight/distance setting. Single source of truth for both input
  /// parsing and display so they never disagree.
  MeasurementUnit? get _unitOverride => Exercises.of(context).unitFor(widget.exercise.exercise.id);

  /// True while the fields are written from the set rather than typed: the
  /// listeners store nothing then, so a sync never writes back mid-build.
  bool _syncing = false;

  @override
  void initState() {
    super.initState();

    _weightController.addListener(_weightListener);
    _repsController.addListener(_repsListener);
    _distanceController.addListener(_distanceListener);
    _durationController.addListener(_durationListener);
    _weightFocus.addListener(_onWeightFocus);
  }

  /// The active workout's plate calculator strip (#132); null elsewhere.
  ValueNotifier<_PlateTarget?>? _plates;

  /// Tells the plate calculator's strip which weight is being typed, on a set
  /// that is loaded with plates.
  void _onWeightFocus() {
    final plates = _plates;
    if (plates == null || !_takesPlates(set.category)) return;
    if (_weightFocus.hasFocus) {
      plates.value = _PlateTarget(
        exercise: exercise.exercise,
        field: _weightController,
        unit: _unitOverride ?? Preferences.of(context).weightUnit,
        row: context,
      );
    } else if (plates.value?.field == _weightController) {
      plates.value = null;
    }
  }

  /// The set's rating, as its last value cell shows it; null while it has
  /// none or the feature is off.
  String? _rpeBadge(BuildContext context) {
    if (!Preferences.watch(context).isOn(.rpe)) return null;
    return switch (set.rpe) {
      double rpe => L.of(context).rpeBadge(_rpeText(context, rpe)),
      null => null,
    };
  }

  /// The set's target for [measure], as its empty cell shows it faintly (#173).
  String? _ghost(TargetMeasure measure) {
    return _Cells(Preferences.of(context), _unitOverride, set.category).ghost(set, measure);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    l = L.of(context);
    _plates = _PlatesScope.of(context);
    final current = Workouts.of(context);
    if (!identical(current, _listened)) {
      _listened?.removeListener(_syncFromSet);
      _listened = current..addListener(_syncFromSet);
    }
    workouts = current;
  }

  /// The [Workouts] [_syncFromSet] listens to.
  Workouts? _listened;

  /// Brings the fields in line with the set when its values change under this
  /// row — ticked from the watch with the numbers shown there (#183). The
  /// fields are read into once, at first layout; without this they would go
  /// on showing the old values, and the next edit would write them back.
  ///
  /// A field being typed into is left alone. The write is silent: each field's
  /// listener stores what it holds, and a round trip through display rounding
  /// would nudge the stored value (60 kg shown as 132.3 lb comes back 60.01).
  void _syncFromSet() {
    if (!mounted) return;
    final prefs = Preferences.of(context);
    _syncField(_weightController, _weightFocus, _weightListener, switch (set.weight) {
      double weight => prefs.weight(weight, unit: _unitOverride),
      null => null,
    });
    _syncField(_repsController, _repsFocus, _repsListener, set.reps?.toString());
    // and a column filled from its header (#225), cardio's included
    _syncField(_distanceController, _distanceFocus, _distanceListener, switch (set.distance) {
      double distance => _shownDistance(prefs, distance),
      null => null,
    });
    _syncField(_durationController, _durationFocus, _durationListener, set.duration?.toDuration());
  }

  void _syncField(TextEditingController field, FocusNode focus, VoidCallback listener, String? shown) {
    if (shown == null || focus.hasFocus || field.text == shown) return;
    // the same number written differently ("60" for "60.0") is no change; a
    // duration ("3:00") is no number, and goes by its text above
    if (double.tryParse(field.text) case double now when now == double.tryParse(shown)) return;
    field
      ..removeListener(listener)
      ..text = shown
      ..addListener(listener);
  }

  @override
  void dispose() {
    _listened?.removeListener(_syncFromSet);
    _weightFocus
      ..removeListener(_onWeightFocus)
      ..dispose();
    _repsFocus.dispose();
    _distanceFocus.dispose();
    _durationFocus.dispose();
    _hasRepsError.dispose();
    _hasWeightError.dispose();
    _hasDistanceError.dispose();
    _hasDurationError.dispose();
    _hasCrossedDismissThreshold.dispose();

    _weightController
      ..removeListener(_weightListener)
      ..dispose();
    _repsController
      ..removeListener(_repsListener)
      ..dispose();
    _distanceController
      ..removeListener(_distanceListener)
      ..dispose();
    _durationController
      ..removeListener(_durationListener)
      ..dispose();

    super.dispose();
  }

  /// The units the weight and distance fields were last written in: the
  /// exercise's own, else the global setting's. Null before the first build.
  ({MeasurementUnit weight, MeasurementUnit distance})? _shownUnits;

  /// Watches the units the fields are written in, and rewrites the fields
  /// after a frame when one changes (#954): from the exercise's menu, or in
  /// Settings for an exercise with no unit of its own. Without it a switch
  /// relabelled the column and kept the number, and 30 lb read "30 kg".
  void _followUnits(BuildContext context) {
    final id = exercise.exercise.id;
    final override = context.select<Exercises, MeasurementUnit?>((exercises) => exercises.unitFor(id));
    final weight = context.select<Preferences, MeasurementUnit>((prefs) => prefs.weightUnit);
    final distance = context.select<Preferences, MeasurementUnit>((prefs) => prefs.distanceUnit);
    final units = (weight: override ?? weight, distance: override ?? distance);
    final before = _shownUnits;
    _shownUnits = units;
    if (before == null || before == units) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reshowInUnits(weight: before.weight != units.weight, distance: before.distance != units.distance);
    });
  }

  /// Writes the set's weight and distance into their fields in the units now
  /// in force, silently: the set already holds them, in metric. Only a field
  /// whose unit changed: the other may be mid-keystroke, and "60." rewritten
  /// as "60" would eat the point.
  ///
  /// A field being typed in is rewritten too. Each keystroke was stored as it
  /// came, read in the old unit, so the text holds nothing the set does not;
  /// left alone it would sit under the new unit's label, and the next
  /// keystroke would be read in that unit.
  void _reshowInUnits({required bool weight, required bool distance}) {
    final prefs = Preferences.of(context);
    void reshow(TextEditingController field, VoidCallback listener, String? shown) {
      if (shown == null || field.text == shown) return;
      field
        ..removeListener(listener)
        ..value = TextEditingValue(
          text: shown,
          selection: .collapsed(offset: shown.length),
        )
        ..addListener(listener);
    }

    if (weight) {
      reshow(_weightController, _weightListener, _shownWeight(prefs));
      // the plate calculator reads the field in the unit it was handed
      if (_weightFocus.hasFocus) _onWeightFocus();
    }
    if (distance) {
      reshow(_distanceController, _distanceListener, switch (set.distance) {
        double distance => _shownDistance(prefs, distance),
        null => null,
      });
    }
  }

  /// The set's stored weight as its field shows it, in the unit in force.
  String? _shownWeight(Preferences prefs) {
    return switch (set.weight) {
      double weight => prefs.weight(weight, unit: _unitOverride),
      null => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    _followUnits(context);
    final ThemeData(
      :textTheme,
      colorScheme: ColorScheme(
        :tertiaryContainer,
        :onTertiaryContainer,
        :surfaceContainerHighest,
        :onSurfaceVariant,
        :primary,
        :error,
        :onError,
      ),
    ) = Theme.of(
      context,
    );
    final L(:deleteSet) = L.of(context);
    // Values sit on the quiet fill whether done or not — the check button
    // alone wears the accent, so a finished workout doesn't read as a wall
    // of accent pills with ink drowning on them.
    final fill = surfaceContainerHighest;

    // builds the background for the dismissed set
    // based on the direction of the swipe
    Widget dismissBackground({Alignment? alignment}) {
      return ValueListenableBuilder<bool>(
        valueListenable: _hasCrossedDismissThreshold,
        builder: (_, hasCrossed, _) {
          return Container(
            color: error,
            child: AnimatedAlign(
              curve: Curves.easeOutCubic,
              duration: const Duration(milliseconds: 200),
              alignment: switch ((hasCrossed, alignment)) {
                // we're swiping right to left
                (true, Alignment(:double x)) when x > _dismissThreshold => Alignment.center,
                (false, Alignment(:double x)) when x > _dismissThreshold => Alignment.centerRight,
                // we're swiping left to right
                (true, Alignment(:double x)) when x < _dismissThreshold => Alignment.center,
                (false, Alignment(:double x)) when x < _dismissThreshold => Alignment.centerLeft,
                _ => Alignment.centerLeft,
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0),
                child: PoppingText(
                  text: deleteSet,
                  style: textTheme.titleSmall?.copyWith(color: onError),
                  trigger: _hasCrossedDismissThreshold,
                ),
              ),
            ),
          );
        },
      );
    }

    final prefs = Preferences.watch(context);

    return Dismissible(
      background: dismissBackground(alignment: Alignment.centerLeft),
      secondaryBackground: dismissBackground(alignment: Alignment.centerRight),
      dismissThresholds: const {DismissDirection.horizontal: _dismissThreshold},
      onDismissed: (_) {
        _hasBuzzedOnDismiss = false;
        widget.onRemoveSet(exercise, set);
      },
      onUpdate: _onSwipe,
      key: ValueKey<String>('_ExerciseSetItem.${set.id}'),
      // the records this set set, on a past workout's page: a row of pills
      // under it, the first of the page's carrying the key its count scrolls to
      child: Column(
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        children: [
          Stack(
            clipBehavior: .none,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4),
                child: Row(
                  children: [
                    _SetTypeButton(
                      key: WorkoutDetailKeys.setTypeFor(exercise.exercise.id, widget.index),
                      set: set,
                      number: widget.number,
                      fill: fill,
                      onSetType: widget.onSetType,
                      onSetRpe: widget.onSetRpe,
                      onSetSides: widget.onSetSides,
                      onSetTarget: widget.onSetTarget,
                      drop: switch ((widget.effort.first == set, widget.effort.last == set)) {
                        (true, true) => .none,
                        (true, false) => .lead,
                        (false, false) => .middle,
                        (false, true) => .last,
                      },
                      onAddDrop: switch (widget.onAddDrop) {
                        final add? when set.setType != .warmup => () => add(exercise, set),
                        _ => null,
                      },
                    ),
                    // absent for someone else's sets (#591), its share kept: the
                    // values stay where one's own are
                    if (widget.showsPrevious)
                      _PreviousCell(
                        previousValue: widget.previousValue,
                        exercise: exercise.exercise,
                        prefs: prefs,
                        onTap: _takePrevious,
                      )
                    else
                      const Spacer(flex: _previousFlex),
                    Expanded(
                      flex: 2,
                      child: Row(
                        children: _buttons(fill),
                      ),
                    ),
                    SizedBox(
                      width: _fixedColumnWidth,
                      height: _fixedButtonHeight,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2.0),
                        child: PrimaryButton.shrunk(
                          key: WorkoutDetailKeys.doneFor(exercise.exercise.id, widget.index),
                          // one press and hold ticks the set and its drops (#614)
                          onLongPress: widget.effort.length > 1 && !widget.isLocked ? _toggleEffort : null,
                          onLongPressHint: widget.effort.every((each) => each.isCompleted)
                              ? L.of(context).untickDropSet
                              : L.of(context).tickDropSet,
                          backgroundColor: switch (set.isCompleted) {
                            true => tertiaryContainer,
                            false => fill,
                          },
                          margin: EdgeInsets.zero,
                          onPressed: () {
                            if (!widget.isLocked) {
                              if (widget.onSetDone case final onSetDone?) {
                                _toggle(onSetDone);
                              } else {
                                switch ((_timing, _canStartStopwatch)) {
                                  // ■ brings the running stopwatch back
                                  case (true, _):
                                    _openStopwatch();
                                  // ▶ starts it, and shows it counting
                                  case (false, true):
                                    _startStopwatch();
                                    _openStopwatch();
                                  // ✓ ticks and unticks as ever
                                  case _:
                                    _onDone(context);
                                }
                              }
                            }
                          },
                          child: Center(
                            child: Opacity(
                              opacity: widget.isLocked ? .5 : 1,
                              child: ListenableBuilder(
                                listenable: workouts.stopwatch,
                                builder: (context, _) {
                                  return switch ((_timing, _canStartStopwatch)) {
                                    (true, _) => Semantics(
                                      label: L.of(context).showSetStopwatch,
                                      child: Icon(Icons.stop_rounded, size: 18, color: primary),
                                    ),
                                    (false, true) => Semantics(
                                      label: L.of(context).timeSet,
                                      child: Icon(Icons.play_arrow_rounded, size: 18, color: onSurfaceVariant),
                                    ),
                                    _ => Semantics(
                                      label: switch (set.isCompleted) {
                                        true => L.of(context).untickSet,
                                        false => L.of(context).tickSet,
                                      },
                                      child: Icon(
                                        Icons.done,
                                        size: 18,
                                        color: switch (set.isCompleted) {
                                          true => onTertiaryContainer,
                                          false => onSurfaceVariant,
                                        },
                                      ),
                                    ),
                                  };
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // 4pt under the row's controls: 2 of the row's own bottom padding
              // and 2 of the next row's top, so a running set keeps its height
              Positioned(
                left: 8,
                right: 8,
                bottom: -2,
                child: ListenableBuilder(
                  listenable: workouts.stopwatch,
                  builder: (context, _) {
                    final stopwatch = workouts.stopwatch;
                    // only a target gives the line something to fill toward
                    return switch ((_timing, set.duration)) {
                      (true, final int target) when target > 0 => ValueListenableBuilder<int>(
                        valueListenable: stopwatch.seconds,
                        builder: (_, seconds, _) {
                          return _StopwatchLine(
                            seconds: seconds,
                            target: target,
                            paused: stopwatch.isPaused,
                          );
                        },
                      ),
                      _ => const SizedBox.shrink(),
                    };
                  },
                ),
              ),
            ],
          ),
          if (RecordMarksScope.of(context, set.id) case final kinds when kinds.isNotEmpty)
            Padding(
              key: switch (RecordMarksScope._of(context)) {
                final RecordMarksScope scope when scope.firstSetId == set.id => scope.first,
                _ => null,
              },
              padding: const .fromLTRB(16, 0, 16, 6),
              child: RecordPills(kinds: kinds),
            ),
          // the one offer of live records (#160), under the set that would
          // have been one; nothing on every other row
          _LiveRecordOffer(setId: set.id),
          // a suspicious entry (#428), on a past workout's page
          if (EntryReviewScope.ofSet(context, set.id) case final Anomaly anomaly)
            Padding(
              padding: const .symmetric(horizontal: 16),
              child: AnomalyMark(anomaly: anomaly),
            ),
        ],
      ),
    );
  }

  @override
  void afterFirstLayout(BuildContext context) {
    _initTextControllers(context);
  }

  @override
  void didUpdateWidget(_ExerciseSetItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    // the set was rebuilt under this row, under its id: a template's target
    // took the place of a value it held (#173), so the fields read it again
    // silently: this is a build, and the set already holds what they show
    if (!identical(oldWidget.set, set)) {
      // the listeners stay attached and stand down: taking them off here and
      // seeding put them back twice, and the second one stored the cleared
      // field during the build
      _syncing = true;
      try {
        for (final field in [_weightController, _repsController, _distanceController, _durationController]) {
          field.clear();
        }
        _initTextControllers(context);
      } finally {
        _syncing = false;
      }
    }
  }

  /// Takes [m], last time's set, into this one's fields: the Previous cell's
  /// tap.
  void _takePrevious(Map<String, dynamic> m) {
    final prefs = Preferences.of(context);
    buzz();
    switch (exercise.exercise.category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .machine:
      case .dumbbell:
      case .barbell:
        switch (m) {
          case {'weight': num weight, 'reps': int reps}:
            _weightController.text = prefs.weight(weight, unit: _unitOverride);
            _repsController.text = '$reps';
          // bodyweight with nothing added: last time had no load
          case {'reps': int reps}:
            _weightController.clear();
            _repsController.text = '$reps';
        }
      case .repsOnly:
        switch (m) {
          case {'reps': int reps}:
            _repsController.text = '$reps';
        }
      case .cardio:
        switch (m) {
          case {'duration': num duration, 'distance': num distance}:
            _durationController.text = duration.toInt().toDuration();
            _distanceController.text = _shownDistance(prefs, distance);
        }
      case .duration:
        switch (m) {
          case {'duration': num duration}:
            _durationController.text = duration.toInt().toDuration();
        }
      case .weightedDistance:
        switch (m) {
          case {'weight': num weight, 'distance': num distance}:
            _weightController.text = prefs.weight(weight, unit: _unitOverride);
            _distanceController.text = _shownDistance(prefs, distance);
        }
      case .weightedDuration:
        switch (m) {
          case {'weight': num weight, 'duration': num duration}:
            _weightController.text = prefs.weight(weight, unit: _unitOverride);
            _durationController.text = duration.toInt().toDuration();
        }
    }
  }

  List<Widget> _buttons(Color color) {
    switch (set.category) {
      case .weightedBodyWeight:
      case .assistedBodyWeight:
      case .barbell:
      case .dumbbell:
      case .machine:
        return [
          Expanded(
            child: _weightCell(color),
          ),
          Expanded(
            child: _TextFieldButton(
              key: WorkoutDetailKeys.repsFor(exercise.exercise.id, widget.index),
              isSetCompleted: set.isCompleted,
              focusNode: _repsFocus,
              controller: _repsController,
              color: color,
              keyboardType: TextInputType.number,
              errorState: _hasRepsError,
              formatters: _integerFormatters,
              semanticLabel: L.of(context).reps,
              badge: _rpeBadge(context),
              ghost: _ghost(.reps),
            ),
          ),
        ];
      case .repsOnly:
        return [
          Expanded(
            child: _TextFieldButton(
              isSetCompleted: set.isCompleted,
              focusNode: _repsFocus,
              controller: _repsController,
              color: color,
              keyboardType: TextInputType.number,
              errorState: _hasRepsError,
              formatters: _integerFormatters,
              semanticLabel: L.of(context).reps,
              badge: _rpeBadge(context),
              ghost: _ghost(.reps),
            ),
          ),
        ];
      case .duration:
        return [
          Expanded(
            child: _durationCell(color),
          ),
        ];
      case .cardio:
        return [
          Expanded(
            child: _distanceCell(color),
          ),
          Expanded(
            child: _durationCell(color),
          ),
        ];
      case .weightedDistance:
        return [
          Expanded(
            child: _weightCell(color),
          ),
          Expanded(
            // the last field of the row carries the RPE, as reps and time do
            child: _distanceCell(color, badge: _rpeBadge(context)),
          ),
        ];
      case .weightedDuration:
        return [
          Expanded(
            child: _weightCell(color),
          ),
          Expanded(
            child: _durationCell(color),
          ),
        ];
    }
  }

  Widget _weightCell(Color color) {
    return _TextFieldButton(
      key: WorkoutDetailKeys.weightFor(exercise.exercise.id, widget.index),
      focusNode: _weightFocus,
      isSetCompleted: set.isCompleted,
      controller: _weightController,
      color: color,
      errorState: _hasWeightError,
      formatters: _floatingPointFormatters,
      semanticLabel: L.of(context).weightUnit,
      ghost: _ghost(.weight),
    );
  }

  // a change of unit rewrites the field: see [_followUnits]
  Widget _distanceCell(Color color, {String? badge}) {
    return _TextFieldButton(
      key: WorkoutDetailKeys.distanceFor(exercise.exercise.id, widget.index),
      isSetCompleted: set.isCompleted,
      focusNode: _distanceFocus,
      controller: _distanceController,
      color: color,
      errorState: _hasDistanceError,
      formatters: _floatingPointFormatters,
      semanticLabel: L.of(context).distanceUnit,
      badge: badge,
      ghost: _ghost(.distance),
    );
  }

  /// [km] as the distance field shows it: a run in kilometres or miles, a
  /// carry in metres or yards (see [Preferences.shortDistance]).
  String _shownDistance(Preferences prefs, num km) {
    return switch (set.category) {
      .weightedDistance => prefs.shortDistance(km, unit: _unitOverride),
      .cardio ||
      .duration ||
      .repsOnly ||
      .barbell ||
      .dumbbell ||
      .machine ||
      .weightedBodyWeight ||
      .assistedBodyWeight ||
      .weightedDuration => prefs.distance(km, unit: _unitOverride),
    };
  }

  Widget _durationCell(Color color) {
    return ListenableBuilder(
      listenable: workouts.stopwatch,
      builder: (context, _) => _TextFieldButton(
        key: WorkoutDetailKeys.durationFor(exercise.exercise.id, widget.index),
        isSetCompleted: set.isCompleted,
        focusNode: _durationFocus,
        controller: _durationController,
        color: color,
        keyboardType: TextInputType.number,
        errorState: _hasDurationError,
        formatters: [TimeFormatter()],
        semanticLabel: L.of(context).duration,
        badge: _rpeBadge(context),
        ghost: _ghost(.duration),
        running: switch (_timing) {
          true => workouts.stopwatch.seconds,
          false => null,
        },
        paused: workouts.stopwatch.isPaused,
        onRunning: _openStopwatch,
      ),
    );
  }

  /// The set stopwatch is on and this row is in the active workout, where it
  /// can run (#171); never in a template or the history editor.
  bool get _stopwatchOn {
    // the row watches Preferences in build; this is also read from a tap
    return Preferences.of(context).isOn(.setStopwatch) &&
        widget.onSetDone == null &&
        !widget.isLocked &&
        set.category.isTimed;
  }

  /// This set's stopwatch is running or paused.
  bool get _timing => _stopwatchOn && workouts.stopwatch.isTiming(set);

  /// A ▶ for done: any timed set not done yet, whatever it holds — a copied
  /// or typed time is the target the stopwatch fills toward — while no other
  /// set is being timed. Another set's stopwatch leaves it a plain ✓.
  bool get _canStartStopwatch => _stopwatchOn && !set.isCompleted && !workouts.stopwatch.isRunning;

  void _startStopwatch() {
    final workout = workouts.activeWorkout;
    if (workout == null) return;
    _durationFocus.unfocus();
    // a refused tick's red is moot once the clock is running
    _hasDurationError.value = false;
    Alarms.of(context).stopActiveExerciseTimer();
    workouts.stopwatch.start(workout, set);
  }

  void _openStopwatch() {
    _showSetStopwatch(
      context,
      title: exercise.exercise.name,
      subtitle: L.of(context).ongoingWorkoutStopwatch(widget.number),
      setId: set.id,
      target: set.duration,
      onDone: _stopStopwatch,
      // the clock dropped: a plain tick with the time the set holds
      onLog: () => _onDone(context),
    );
  }

  Future<void> _stopStopwatch() async {
    final seconds = workouts.stopwatch.stop();
    await workouts.editSet(set, duration: seconds);
    if (!mounted) return;
    _hasDurationError.value = seconds <= 0;
    _durationController
      ..removeListener(_durationListener)
      ..text = seconds.toDuration()
      ..addListener(_durationListener);
    if (set.canBeCompleted) {
      await _onDone(context);
    } else {
      switch (set.category) {
        case .cardio:
          _distanceFocus.requestFocus();
        case .weightedDuration:
          _weightFocus.requestFocus();
        case .duration ||
            .repsOnly ||
            .barbell ||
            .dumbbell ||
            .machine ||
            .weightedBodyWeight ||
            .assistedBodyWeight ||
            .weightedDistance:
          break;
      }
    }
  }

  /// The duration field as seconds for a tick: an empty or zero time is an
  /// error, as an empty reps field is, rather than a set logged at 0:00.
  int _timedSeconds() {
    return switch (_parseDuration()) {
      > 0 && final seconds => seconds,
      _ => throw const FormatException('no duration'),
    };
  }

  /// A tick on a ghost row takes its target as the set (#173); the fields
  /// follow the set, and a focused one would be left out.
  Future<void> _takeTarget() async {
    _repsFocus.unfocus();
    _weightFocus.unfocus();
    _distanceFocus.unfocus();
    _durationFocus.unfocus();
    await workouts.acceptTarget(set);
  }

  /// A tick on a screen with its own ([_ExerciseSetItem.onSetDone]). A target
  /// that leaves the set short of what it takes ticks nothing, and says what is
  /// missing, as [_onDone] does.
  Future<void> _toggle(void Function(WorkoutExercise, ExerciseSet) onSetDone) async {
    if (!set.isCompleted && set.target != null) {
      await _takeTarget();
      if (!mounted) return;
      if (!set.canBeCompleted) return _showErrors();
      _clearErrors();
    }
    onSetDone(exercise, set);
  }

  /// Ticks every set of the effort that can be ticked, or, when all of them
  /// already are, unticks them all (#614): the long press on any of its ticks.
  /// Through the path one tick takes, so a screen with its own keeps it. In a
  /// live workout the rest starts, as it does after the effort's last tick.
  Future<void> _toggleEffort() async {
    final effort = widget.effort;
    final untick = effort.every((each) => each.isCompleted);
    if (!untick) {
      for (final each in effort.where((each) => !each.isCompleted).toList()) {
        await workouts.acceptTarget(each);
      }
      if (!mounted) return;
    }
    final targets = effort
        .where(
          (each) => untick || (!each.isCompleted && each.canBeCompleted),
        )
        .toList();
    // a row with nothing a set can take says so, as its own tick would
    if (!untick && !set.isCompleted && !set.canBeCompleted) _showErrors();
    if (targets.isEmpty) return;
    buzz();
    for (final each in targets) {
      switch ((widget.onSetDone, untick)) {
        case (final toggle?, _):
          toggle(exercise, each);
        case (null, true):
          workouts.markSetAsIncomplete(exercise, each);
        case (null, false):
          workouts.markEdited(each);
          workouts.markSetAsComplete(exercise, each);
      }
    }
    if (!untick && widget.onSetDone == null && mounted) await _startTimer(context);
  }

  void _clearErrors() {
    _hasWeightError.value = false;
    _hasRepsError.value = false;
    _hasDistanceError.value = false;
    _hasDurationError.value = false;
  }

  /// Marks the fields that hold nothing a set can take.
  void _showErrors() {
    _hasRepsError.value = int.tryParse(_repsController.text) == null;
    _hasWeightError.value = double.tryParse(_weightController.text) == null;
    _hasDistanceError.value = double.tryParse(_distanceController.text) == null;
    _hasDurationError.value = _parseDuration() <= 0;
  }

  Future<void> _onDone(BuildContext context) async {
    final workouts = Workouts.of(context);
    if (set.isCompleted) {
      return workouts.markSetAsIncomplete(exercise, set);
    }

    if (set.target != null) {
      await _takeTarget();
      if (!context.mounted) return;
      // the set now holds the target as stored; reading it back out of the
      // fields would put it through display rounding, and a carry's 40 m
      // through a field that shows 0.04 km as "0"
      if (set.canBeCompleted) {
        _clearErrors();
        workouts.markEdited(set);
        workouts.markSetAsComplete(exercise, set);
        _startTimer(context);
        return;
      }
    }

    try {
      switch (set.category) {
        case .weightedBodyWeight:
          _setMeasurements(
            weight: double.tryParse(_weightController.text), // we'll allow null for this
            reps: int.parse(_repsController.text),
          );
          _hasWeightError.value = false;
          _hasRepsError.value = false;
        case .assistedBodyWeight:
        case .machine:
        case .dumbbell:
        case .barbell:
          _setMeasurements(
            weight: double.parse(_weightController.text),
            reps: int.parse(_repsController.text),
          );
          _hasWeightError.value = false;
          _hasRepsError.value = false;
        case .repsOnly:
          _setMeasurements(
            reps: int.parse(_repsController.text),
          );
          _hasRepsError.value = false;
        case .cardio:
          final seconds = _timedSeconds();

          _setMeasurements(
            distance: double.parse(_distanceController.text),
            duration: seconds,
          );
          _hasDurationError.value = false;
          _hasDistanceError.value = false;
          _durationController.text = seconds.toDuration();
        case .duration:
          final seconds = _timedSeconds();
          _setMeasurements(duration: seconds);
          _hasDurationError.value = false;
          _durationController.text = seconds.toDuration();
        case .weightedDistance:
          _setMeasurements(
            weight: double.parse(_weightController.text),
            distance: double.parse(_distanceController.text),
          );
          _hasWeightError.value = false;
          _hasDistanceError.value = false;
        case .weightedDuration:
          final seconds = _timedSeconds();
          _setMeasurements(
            weight: double.parse(_weightController.text),
            duration: seconds,
          );
          _hasWeightError.value = false;
          _hasDurationError.value = false;
          _durationController.text = seconds.toDuration();
      }

      if (set.canBeCompleted) {
        workouts.markSetAsComplete(exercise, set);
        _startTimer(context);
      }

      _repsFocus.unfocus();
      _weightFocus.unfocus();
      _distanceFocus.unfocus();
      _durationFocus.unfocus();
    } on FormatException {
      _showErrors();
    }
  }

  void _onSwipe(DismissUpdateDetails details) {
    switch (details.progress) {
      case > _dismissThreshold:
        if (!_hasBuzzedOnDismiss) {
          buzz();
          _hasBuzzedOnDismiss = true;
        }

        _hasCrossedDismissThreshold.value = true;
      default:
        if (_hasBuzzedOnDismiss) {
          _hasBuzzedOnDismiss = false;
        }
        _hasCrossedDismissThreshold.value = false;
    }
  }

  /// After a tick: the rest, and in a superset (#159) the member that comes
  /// next brought into view — mid-round instead of a rest, since a superset
  /// rests once, after the round; and with it, the next round's first.
  Future<void> _startTimer(BuildContext context) async {
    // a drop set rests once, after its last drop (#614): straight into the
    // lighter weight until then
    if (widget.effort.any((each) => !each.isCompleted)) return;
    final workouts = Workouts.of(context);
    final workout = workouts.activeWorkout;
    if (workout?.nextInGroup(exercise) case (WorkoutExercise next, _) when next != exercise) {
      workouts.pointAt(next.id);
    }
    if (workout?.restOfRound(exercise).isNotEmpty ?? false) return;

    final timer = restAfter(context, exercise);

    if (timer == null) return;

    return showCountdownDialog(
      context,
      timer,
      exerciseId: exercise.id,
      scheduleNotification: _scheduleNotification,
    );
  }

  Future<void> _scheduleNotification(DateTime when) => scheduleRestNotification(context, exercise, when);

  /// Reads the set into its fields, silently, as [_syncFromSet] does: what a
  /// template prescribed is not the user's typing. Through the listeners it
  /// counted as typed ([Workouts.markEdited]), so finishing an untouched
  /// template offered to save every prescribed set as done.
  void _initTextControllers(BuildContext context) {
    final prefs = Preferences.of(context);
    var ExerciseSet(:reps, :weight, :distance, :duration) = set;

    void seed(TextEditingController field, VoidCallback listener, String? shown) {
      if (shown == null) return;
      field
        ..removeListener(listener)
        ..text = shown
        ..addListener(listener);
    }

    seed(_weightController, _weightListener, switch (weight) {
      double weight => prefs.weight(weight, unit: _unitOverride),
      null => null,
    });
    seed(_repsController, _repsListener, reps?.toString());
    seed(_distanceController, _distanceListener, switch (distance) {
      double distance => _shownDistance(prefs, distance),
      null => null,
    });
    seed(_durationController, _durationListener, duration?.toDuration());
  }

  /// Parses the weight input from `_weightController` and updates the set's weight measurement.
  ///
  /// 0 is a weight (#383): a dip without the belt, a template's load skipped
  /// today. Refusing it here left the set on its old load, which the watch
  /// and the lock screen then showed and a tick from the watch logged.
  void _weightListener() {
    if (_syncing || !context.mounted) return;
    bool hasChanged = false;
    if (double.tryParse(_weightController.text) case double weight when weight >= 0) {
      _setMeasurements(weight: weight);
      hasChanged = true;
    } else if (_weightController.text.trim().isEmpty) {
      hasChanged = _clearMeasurement(.weight, set.weight);
    }

    if (hasChanged) {
      Workouts.of(context).storeMeasurements(set);
    }
  }

  /// Parses the reps input from `_repsController` and updates the set's reps measurement.
  void _repsListener() {
    if (_syncing || !context.mounted) return;
    bool hasChanged = false;

    if (int.tryParse(_repsController.text) case int reps when reps > 0) {
      _setMeasurements(reps: reps);
      hasChanged = true;
    } else if (_repsController.text.trim().isEmpty) {
      hasChanged = _clearMeasurement(.reps, set.reps);
    }

    if (hasChanged) {
      Workouts.of(context).storeMeasurements(set);
    }
  }

  /// Parses the distance input from `_distanceController` and updates the set's distance.
  void _distanceListener() {
    if (_syncing || !context.mounted) return;
    bool hasChanged = false;

    if (double.tryParse(_distanceController.text) case double distance when distance > 0) {
      _setMeasurements(distance: distance);
      hasChanged = true;
    } else if (_distanceController.text.trim().isEmpty) {
      hasChanged = _clearMeasurement(.distance, set.distance);
    }

    if (hasChanged) {
      Workouts.of(context).storeMeasurements(set);
    }
  }

  /// Parses the duration input from `_durationController` and updates the set's duration.
  ///
  /// This function ensures that only valid numeric inputs are processed.
  ///
  /// Example inputs and their parsed values:
  /// ```dart
  /// "5"       -> 5 seconds
  /// "50"      -> 50 seconds
  /// "5:00"    -> 300 seconds (5 minutes)
  /// "50:00"   -> 3000 seconds (50 minutes)
  /// "5:00:00" -> 18000 seconds (5 hours)
  /// "3:33"    -> 213 seconds (3 minutes, 33 seconds)
  /// "01:02:03" -> 3723 seconds (1 hour, 2 minutes, 3 seconds)
  /// ```
  ///
  /// If the parsed duration is greater than 0, it updates the stored workout measurements.
  void _durationListener() {
    if (_syncing || !context.mounted) return;
    bool hasChanged = false;

    final seconds = _parseDuration();

    if (seconds > 0) {
      set.setMeasurements(duration: seconds);
      hasChanged = true;
    } else if (_durationController.text.trim().isEmpty) {
      hasChanged = _clearMeasurement(.duration, set.duration);
    }

    if (hasChanged) {
      Workouts.of(context).storeMeasurements(set);
    }
  }

  int _parseDuration() {
    return switch (_durationController.text.split(':').toList()) {
      [String s] => _parse(s),
      [String m, String s] => _parse(m) * 60 + _parse(s),
      [String h, String m, String s] => _parse(h) * 3600 + _parse(m) * 60 + _parse(s),
      _ => throw const FormatException(),
    };
  }

  static int _parse(String v) => int.tryParse(v) ?? 0;

  /// A field emptied empties the set's value too, so nothing still logs what
  /// the row no longer shows: a long press ticks a drop set from its sets, not
  /// from rows it cannot read (#614). False when there was nothing to clear.
  bool _clearMeasurement(ExerciseSetField field, Object? stored) {
    if (stored == null || !context.mounted) return false;
    Workouts.of(context).markEdited(set);
    set.clearMeasurements({field});
    return true;
  }

  void _setMeasurements({double? weight, int? reps, int? duration, double? distance}) {
    if (!context.mounted) return;
    final prefs = Preferences.of(context);
    final Preferences(:distanceUnit, :weightUnit) = prefs;
    final override = _unitOverride;

    // the user typed this, as opposed to a template having prescribed it —
    // `Workouts` needs the difference to know what a finish may keep
    Workouts.of(context).markEdited(set);

    // a field that still shows what the set holds keeps it: its text is the
    // stored value rounded for display, and read back it would log another
    // load or distance (#954: 100 kg shown as "220.5" lb came back 100.02)
    final keepsWeight = _weightController.text == _shownWeight(prefs);
    final keepsDistance = switch (set.distance) {
      double stored => _distanceController.text == _shownDistance(prefs, stored),
      null => false,
    };

    // we're storing in metric, converting from the exercise's effective unit
    set.setMeasurements(
      duration: duration,
      weight: switch ((weight, override ?? weightUnit)) {
        (null, _) => null,
        (double _, _) when keepsWeight => set.weight,
        (double w, .imperial) => w.asKilograms,
        (double w, .metric) => w,
      },
      reps: reps,
      distance: switch ((distance, set.category, override ?? distanceUnit)) {
        (null, _, _) => null,
        (double _, _, _) when keepsDistance => set.distance,
        // a carry is typed in metres or yards
        (double d, .weightedDistance, final unit) => prefs.shortDistanceStored(d, unit: unit),
        (double d, _, .imperial) => d.asKilometers,
        (double d, _, .metric) => d,
      },
    );
  }
}

/// A set's time as its row writes it; the watch's row reads the same (#825).
extension SetClock on int {
  /// Converts a duration in seconds into a formatted string (`hh:mm:ss`, `mm:ss`, or `ss`).
  ///
  /// - If the duration is 3600 seconds or more, it returns `h:mm:ss`.
  /// - If the duration is 60 seconds or more, it returns `m:ss`.
  /// - Otherwise, it returns `s` (single number for seconds).
  ///
  /// Examples:
  /// ```dart
  /// 5.toDuration();      // "5"
  /// 50.toDuration();     // "50"
  /// 180.toDuration();    // "3:00"
  /// 3000.toDuration();   // "50:00"
  /// 18000.toDuration();  // "5:00:00"
  /// 3723.toDuration();   // "1:02:03"
  /// ```
  String toDuration() {
    if (this < 60) return '00:${_pad(this)}';
    final minutes = (this ~/ 60) % 60;
    final hours = this ~/ 3600;
    final seconds = this % 60;

    if (hours > 0) {
      return '$hours:${_pad(minutes)}:${_pad(seconds)}';
    }
    return '$minutes:${_pad(seconds)}';
  }

  static String _pad(int n) => n.toString().padLeft(2, '0');
}

/// Last time's set beside this one: a pill that copies it in, or a dash where
/// there is nothing to copy.
class _PreviousCell extends StatelessWidget {
  final Map<String, dynamic>? previousValue;
  final Exercise exercise;
  final Preferences prefs;
  final void Function(Map<String, dynamic>) onTap;

  const new({
    this.previousValue,
    required this.exercise,
    required this.prefs,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: _previousFlex,
      child: Center(
        child: switch (previousValue) {
          // only a previous that shows real values gets the tappable
          // pill — a legacy row missing its category's fields renders
          // a bare dash, same as no previous at all
          Map<String, dynamic> m when PreviousSet.represents(exercise, m) => PrimaryButton.shrunk(
            backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            margin: const .all(4),
            child: PreviousSet(
              previousValue: m,
              exercise: exercise,
              prefs: prefs,
            ),
            onPressed: () => onTap(m),
          ),
          _ => const Text(_emptyValue),
        },
      ),
    );
  }
}

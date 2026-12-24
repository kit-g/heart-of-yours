library;

import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:math';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show AsyncCallback, listEquals;
import 'package:flutter/services.dart';
import 'package:heart/core/env/notifications.dart';
import 'package:heart/core/env/watch.dart';
import 'package:heart/core/utils/assets.dart';
import 'package:heart/core/utils/column_fill.dart';
import 'package:heart/core/utils/replacements.dart';
import 'package:heart/core/utils/image_picker.dart';
import 'package:heart/core/utils/goal_crossings.dart';
import 'package:heart/core/utils/goals.dart';
import 'package:heart/core/utils/live_goals.dart';
import 'package:heart/core/utils/live_records.dart';
import 'package:heart/core/utils/misc.dart';
import 'package:heart/core/utils/plates.dart';
import 'package:heart/core/utils/scrolls.dart';
import 'package:heart/core/utils/shown_programs.dart';
import 'package:heart/core/utils/records.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/core/utils/weeks.dart';
import 'package:heart/presentation/navigation/router/router.dart';
import 'package:heart/presentation/routes/exercises/exercises.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/part_of_program.dart';
import 'package:heart/presentation/widgets/note.dart';
import 'package:heart/presentation/widgets/push_note.dart' show BelowPushNote;
import 'package:heart/presentation/widgets/responsive/metrics.dart';
import 'package:heart/presentation/widgets/confetti.dart';
import 'package:heart/presentation/widgets/countdown.dart';
import 'package:heart/presentation/widgets/duration_picker.dart';
import 'package:heart/presentation/widgets/feature_copy.dart';
import 'package:heart/presentation/widgets/feature_offer.dart';
import 'package:heart/presentation/widgets/entry_review.dart';
import 'package:heart/presentation/widgets/exercises/exercises.dart';
import 'package:heart/presentation/widgets/exercises/exercise_picker_dialog.dart' show showSingleExercisePicker;
import 'package:heart/presentation/widgets/exercises/movement_copy.dart';
import 'package:heart/presentation/widgets/exercises/new_exercise_dialog.dart';
import 'package:heart/presentation/widgets/formatters.dart';
import 'package:heart/presentation/widgets/goals/goals.dart' show GoalJudge, goalJudge, goalTargetLabel, goalTitle;
import 'package:heart/presentation/widgets/exercises/previous_exercise.dart' show PreviousSet;
import 'package:heart/presentation/widgets/exercises/previous_exercise.dart';
import 'package:heart/presentation/widgets/image.dart';
import 'package:heart/presentation/widgets/menu.dart';
import 'package:heart/presentation/widgets/popping_text.dart';
import 'package:heart/presentation/widgets/selection_controls.dart';
import 'package:heart/presentation/widgets/setting_picker.dart' show SettingSwitcher;
import 'package:heart/presentation/widgets/vector.dart';
import 'package:heart/presentation/widgets/whole_words.dart';
import 'package:heart/presentation/widgets/workout/growth_measure.dart';
import 'package:heart/presentation/widgets/workout/previous_scope.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' hide Health;
import 'package:heart_state/heart_state.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:material_ui/material_ui.dart';

import 'rest.dart';
import 'timer.dart';

part 'default_rest.dart';
part 'empty_state.dart';
part 'exercise_item.dart';
part 'exercise_note.dart';
part 'program_base.dart';
part 'record_marks.dart';
part 'feedback.dart';
part 'growth_picker.dart';
part 'keys.dart';
part 'live_records.dart';
part 'plan.dart';
part 'plates.dart';
part 'set_item.dart';
part 'set_stopwatch.dart';
part 'rpe.dart';
part 'set_type.dart';
part 'sides.dart';
part 'superset.dart';
part 'target.dart';
part 'text_field_button.dart';
part 'utils.dart';
part 'warmups.dart';
part 'workout_note.dart';

/// Puts [picked] in [slot]'s place on the sheet (#349, #354). [suggested] is
/// whether the picker offered it.
typedef ReplaceExercise = Future<void> Function(WorkoutExercise slot, Exercise picked, {required bool suggested});

enum _WorkoutOption { editImage, editName, editNote, pause }

class WorkoutDetail extends StatefulWidget {
  final Iterable<WorkoutExercise> exercises;
  final Widget? appBar;
  final ScrollController? controller;
  final List<Widget>? slivers;

  /// After everything else, below the add-exercises button.
  final List<Widget>? trailingSlivers;
  final void Function(WorkoutExercise) onDragExercise;
  final void Function(WorkoutExercise) onAddSet;
  final Future<void> Function(WorkoutExercise, String?)? onNoteChanged;
  final void Function(WorkoutExercise) onRemoveExercise;
  final void Function(WorkoutExercise dragged, WorkoutExercise current) onSwapExercise;
  final void Function(WorkoutExercise, ExerciseSet) onRemoveSet;
  final void Function(WorkoutExercise, ExerciseSet)? onSetDone;

  /// Adds a drop to the effort a set is part of (#614), from the set's popup.
  /// Without it the popup has no such row.
  final void Function(WorkoutExercise, ExerciseSet)? onAddDrop;

  /// Marks a set as a warm-up, drop or failure set, or a plain one again
  /// (#151). Without it the set numbers are not buttons.
  final void Function(ExerciseSet, SetType)? onSetType;

  /// Rates a set, or clears its rating (#234), from the set-number popup.
  /// Without it, as in a template, sets carry no RPE and the popup no ratings.
  final void Function(ExerciseSet, double?)? onSetRpe;

  /// Says which sides a set did (#624), from the set-number popup, on an
  /// exercise done one side at a time. Without it the popup has no such row.
  final void Function(ExerciseSet, SetSides)? onSetSides;

  /// Sets what a set aims for (#173), from the set-number popup. Only a
  /// template's editor plans sets; without it the popup has no target row.
  final void Function(ExerciseSet, SetTarget?)? onSetTarget;

  /// Adds warm-up sets before an exercise's first working set (#158), from its
  /// menu and from the feature's one offer. Only the workout in progress does.
  final AddWarmups? onAddWarmups;

  /// Whether each exercise says its program's plan in a line under its name
  /// (#349): a program's workout while its program is shown.
  final bool showsPlan;

  /// The program the workout or template shown here is a session of, if any:
  /// what its rests, set types and replacements follow ([planShown]), decided
  /// once here of this workout, never of the active one (#593).
  final String? programId;

  /// Puts another exercise in one's place, before any of its sets is ticked:
  /// an open slot's swap within its pattern (#349), and any other exercise's
  /// replace, with suggestions (#354). Without it, nothing is replaced.
  final ReplaceExercise? onReplaceExercise;

  /// Joins an exercise and its neighbour in a superset (#159), and takes one
  /// out of its own. Without them the sheet still shows its groups, and
  /// offers nothing to change them.
  final void Function(WorkoutExercise exercise, WorkoutExercise neighbour)? onGroup;
  final void Function(WorkoutExercise)? onLeaveGroup;
  final void Function(Iterable<Exercise>) onAddExercises;
  final bool needsCancelWorkoutButton;
  final bool allowsCompletingSet;

  /// Whether the one offer of default rest (#174) may appear under an
  /// exercise: the active workout's sheet, where a tick starts a rest — not a
  /// past workout being edited, where it does not.
  final bool offersDefaultRest;
  final Iterable<WorkoutImage>? workoutImages;
  final Future<void> Function(Iterable<Media>, {required int startingIndex, String? workoutId})? onTapImage;
  final String? workoutId;

  /// Opens an exercise's own page, with this account's charts and records.
  /// Without it, as in someone else's workout (#560), its name is no button.
  final void Function(Exercise)? onTapExercise;

  /// Whether a note on an exercise can be pinned to it, or a pinned one taken
  /// off: this account's own notes, which someone else's workout (#560) has
  /// nothing to do with. Its note in this workout is [onNoteChanged]'s.
  final bool pinsNotes;

  final Future<void> Function(WorkoutImage)? onDeleteImage;

  const new({
    super.key,
    required this.exercises,
    this.appBar,
    this.controller,
    this.slivers,
    this.trailingSlivers,
    required this.onDragExercise,
    required this.onAddSet,
    this.onNoteChanged,
    required this.onRemoveSet,
    this.onAddDrop,
    this.onSetDone,
    this.onSetType,
    this.onSetRpe,
    this.onSetSides,
    this.onSetTarget,
    this.onAddWarmups,
    this.showsPlan = false,
    this.programId,
    this.onReplaceExercise,
    this.onGroup,
    this.onLeaveGroup,
    required this.onRemoveExercise,
    required this.onSwapExercise,
    required this.onAddExercises,
    this.needsCancelWorkoutButton = true,
    required this.allowsCompletingSet,
    this.offersDefaultRest = false,
    this.workoutImages,
    this.onDeleteImage,
    this.onTapImage,
    this.workoutId,
    this.onTapExercise,
    this.pinsNotes = true,
  });

  @override
  State<WorkoutDetail> createState() => _WorkoutDetailState();
}

class _WorkoutDetailState extends State<WorkoutDetail> with HasHaptic<WorkoutDetail> {
  final _focusNode = FocusNode();
  final _searchController = TextEditingController();
  final _beingDragged = ValueNotifier<WorkoutExercise?>(null);
  final _currentlyHoveredExercise = ValueNotifier<WorkoutExercise?>(null);

  Iterable<WorkoutExercise> get exercises => widget.exercises;

  @override
  void dispose() {
    _focusNode.dispose();
    _searchController.dispose();
    _beingDragged.dispose();
    _currentlyHoveredExercise.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final L(
      :startNewWorkout,
      :startWorkout,
      :addExercises,
      :cancelWorkout,
      :addSet,
      set: setCopy,
      :previous,
      :restTimer,
    ) = L.of(
      context,
    );

    final ThemeData(
      scaffoldBackgroundColor: backgroundColor,
      :colorScheme,
      :textTheme,
      :platform,
    ) = Theme.of(
      context,
    );

    return _Plan(
      shown: planShown(context, widget.programId, listen: true),
      programId: widget.programId,
      child: CustomScrollView(
        controller: widget.controller,
        physics: const ClampingScrollPhysics(),
        slivers: [
          if (widget.appBar case Widget appbar)
            appbar
          else
            const SliverToBoxAdapter(
              child: SizedBox(height: 4),
            ),
          // a column of rows, not the whole pane (#592), inside the scroll view
          // so the pane still scrolls from either side and its bar sits at the edge
          SliverLayoutBuilder(
            builder: (context, constraints) => SliverPadding(
              padding: .symmetric(horizontal: max(0, (constraints.crossAxisExtent - setTableWidth) / 2)),
              sliver: SliverMainAxisGroup(
                slivers: [
                  ...?widget.slivers,
                  SliverToBoxAdapter(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      transitionBuilder: (child, animation) {
                        return FadeTransition(
                          opacity: animation,
                          child: SizeTransition(
                            sizeFactor: animation,
                            alignment: const Alignment(0, -1),
                            child: child,
                          ),
                        );
                      },
                      child: switch (widget.workoutImages) {
                        null => const SizedBox.shrink(),
                        Iterable i when i.isEmpty => const SizedBox.shrink(),
                        Iterable<WorkoutImage> images => Padding(
                          padding: const .only(top: 8),
                          child: _Media(
                            images: images.toList(),
                            onTapImage: (index) => widget.onTapImage?.call(
                              images,
                              startingIndex: index,
                              workoutId: widget.workoutId,
                            ),
                            onDeleteImage: (image) async => await widget.onDeleteImage?.call(image),
                          ),
                        ),
                      },
                    ),
                  ),
                  switch (exercises.isEmpty) {
                    true => const _EmptyState(size: 320),
                    false => _exerciseList(colorScheme, addSet, setCopy, previous),
                  },
                  SliverToBoxAdapter(
                    child: DragTarget<WorkoutExercise>(
                      onWillAcceptWithDetails: (_) {
                        _currentlyHoveredExercise.value = null;
                        return true;
                      },
                      onLeave: (_) {
                        _currentlyHoveredExercise.value = null;
                      },
                      onAcceptWithDetails: (details) {
                        widget.onDragExercise(details.data);
                      },
                      builder: (_, _, _) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Column(
                            children: [
                              PrimaryButton.wide(
                                onPressed: () {
                                  _showExerciseDialog(context);
                                },
                                key: WorkoutDetailKeys.addExercises,
                                child: Center(
                                  child: Text(addExercises),
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (widget.needsCancelWorkoutButton) ...[
                                PrimaryButton.wide(
                                  key: WorkoutDetailKeys.cancelWorkout,
                                  onPressed: () {
                                    showCancelWorkoutDialog(
                                      context,
                                      onFinish: () {
                                        Scrolls.of(context)
                                          ..resetExerciseStack()
                                          ..resetHistoryStack();
                                      },
                                    );
                                  },
                                  backgroundColor: colorScheme.errorContainer,
                                  child: Center(
                                    child: Text(
                                      cancelWorkout,
                                      style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 60),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  ...?widget.trailingSlivers,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Resolves a drop onto [target] into the two reordering primitives the model
  /// actually has — insert-before and append — picking between them by drag
  /// direction, so the move matches where [_dropSlot] drew the indicator.
  ///
  /// Every consumer of this widget reorders by insert-before, so resolving
  /// direction here keeps the fix in one place rather than in each screen's own
  /// `swap`.
  void _onDrop(WorkoutExercise dragged, WorkoutExercise target) {
    final items = exercises.toList();

    switch (dropIndex(items, dragged, target)) {
      case null:
        return;
      case int index when index >= items.length:
        widget.onDragExercise(dragged);
      case int index:
        widget.onSwapExercise(dragged, items[index]);
    }
  }

  /// A gap reserved above *every* row for as long as a drag is in progress, so
  /// that moving the drop indicator around never changes a row's height.
  /// Inserting the divider only under the hovered row pushed that row out from
  /// under the pointer, which flipped the hover to its neighbour and back.
  Widget _dropSlot({required bool active}) {
    return SizedBox(
      height: _dropIndicatorHeight,
      child: switch (active) {
        true => _divider,
        false => null,
      },
    );
  }

  SliverList _exerciseList(ColorScheme colorScheme, String addSet, String setCopy, String previous) {
    final items = exercises.toList();
    final warmupsAnchor = switch (widget.onAddWarmups) {
      null => null,
      _ => _warmupsAnchor(items, Preferences.watch(context), Exercises.watch(context)),
    };
    return SliverList.builder(
      itemCount: items.length + 1,
      itemBuilder: (_, index) {
        if (index == items.length) {
          return ValueListenableBuilder<WorkoutExercise?>(
            valueListenable: _currentlyHoveredExercise,
            builder: (_, hoveredOver, _) {
              return ValueListenableBuilder<WorkoutExercise?>(
                valueListenable: _beingDragged,
                builder: (_, dragged, _) {
                  return DragTarget<WorkoutExercise>(
                    onWillAcceptWithDetails: (_) {
                      _currentlyHoveredExercise.value = null;
                      return true;
                    },
                    onLeave: (_) {
                      _currentlyHoveredExercise.value = null;
                    },
                    onAcceptWithDetails: (details) {
                      widget.onDragExercise(details.data);
                    },
                    builder: (_, _, _) {
                      return Column(
                        children: [
                          if (dragged != null)
                            _dropSlot(active: dropIndex(items, dragged, hoveredOver) == items.length),
                          const SizedBox(height: 12),
                        ],
                      );
                    },
                  );
                },
              );
            },
          );
        }

        final set = items[index];
        return ValueListenableBuilder<WorkoutExercise?>(
          valueListenable: _currentlyHoveredExercise,
          builder: (_, hoveredOver, _) {
            return ValueListenableBuilder<WorkoutExercise?>(
              valueListenable: _beingDragged,
              builder: (_, dragged, _) {
                return Column(
                  children: [
                    if (dragged != null) _dropSlot(active: dropIndex(items, dragged, hoveredOver) == index),
                    Selector<Workouts, bool>(
                      builder: (_, isPointedAt, _) {
                        final group = items.groupOf(set);
                        return _BroughtIntoView(
                          pointed: isPointedAt,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 500),
                            color: isPointedAt ? colorScheme.primary : Colors.transparent,
                            child: _GroupRail(
                              group: group,
                              exercise: set,
                              child: _WorkoutExerciseItem(
                                onNoteChanged: widget.onNoteChanged,
                                index: index,
                                exercise: set,
                                copy: addSet,
                                firstColumnCopy: setCopy,
                                secondColumnCopy: previous,
                                dragState: _beingDragged,
                                currentlyHoveredItem: _currentlyHoveredExercise,
                                onAddSet: widget.onAddSet,
                                onRemoveSet: widget.onRemoveSet,
                                onAddDrop: widget.onAddDrop,
                                onSetDone: widget.onSetDone,
                                onSetType: widget.onSetType,
                                onSetRpe: widget.onSetRpe,
                                onSetSides: widget.onSetSides,
                                onSetTarget: widget.onSetTarget,
                                onAddWarmups: widget.onAddWarmups,
                                offersWarmups: warmupsAnchor == set.id,
                                showsPlan: widget.showsPlan,
                                onReplaceExercise: widget.onReplaceExercise,
                                onGroup: widget.onGroup,
                                onLeaveGroup: widget.onLeaveGroup,
                                group: group,
                                before: switch (index) {
                                  0 => null,
                                  _ => items[index - 1],
                                },
                                after: items.elementAtOrNull(index + 1),
                                onRemoveExercise: widget.onRemoveExercise,
                                onSwapExercise: _onDrop,
                                onDragStarted: () {
                                  _beingDragged.value = set;
                                },
                                onDragEnded: () {
                                  buzz();
                                  _beingDragged.value = null;
                                  _currentlyHoveredExercise.value = null;
                                },
                                allowCompleting: widget.allowsCompletingSet,
                                onTapExercise: widget.onTapExercise,
                                pinsNotes: widget.pinsNotes,
                                // this account's last time, beside its own sets only (#591)
                                showsPrevious: !PreviousScope.isSomeoneElses(context),
                              ),
                            ),
                          ),
                        );
                      },
                      selector: (_, provider) => provider.pointedAtExercise == set.id,
                    ),
                    if (widget.offersDefaultRest) _DefaultRestOffer(exercise: set),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Future<Object?> _showExerciseDialog(BuildContext context) {
    final ThemeData(
      colorScheme: ColorScheme(surfaceContainerLowest: color),
      :textTheme,
    ) = Theme.of(
      context,
    );
    final L(:add, :close, :newExercise) = L.of(context);
    // captured before the dialog: the cleanup below outlives this State's context
    final allExercises = Exercises.of(context);
    return showDialog(
      context: context,
      builder: (context) {
        final exercises = Exercises.watch(context);

        // A new exercise is picked the way an existing one is: ticked, for
        // Add to bring in with the rest. The search shows it, so the tick is
        // in view (#529), and no filter the new one fails stands in the way.
        Future<void> create([String? name]) async {
          if (await showNewExerciseDialog(context, name: name) case Exercise made) {
            exercises
              ..clearFilters()
              ..select(made);
            _searchController.text = made.name;
            // the search was the way in, not something still being typed: its
            // cursor and handle would otherwise stay behind under the field
            _focusNode.unfocus();
          }
        }

        // a list of names, at a dialog's width: the whole of a tablet window
        // is a long way for the eye to travel from a name to its tick
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: dialogWidth),
            child: Card(
              child: ExercisePicker(
                appBar: SliverPersistentHeader(
                  pinned: true,
                  // grows with the count and Add beside it (#769)
                  delegate: FixedHeightHeaderDelegate.following(
                    context,
                    text: textTheme.labelLarge,
                    backgroundColor: color,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: close,
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                          ),
                        ),
                        Expanded(
                          child: Row(
                            mainAxisAlignment: .end,
                            spacing: 16,
                            children: [
                              // Scaled down where there is no room for it,
                              // never cut: in most languages the number comes
                              // last, and an ellipsis took it first (#827).
                              if (exercises.selected.length case int selected when selected > 1)
                                Flexible(
                                  flex: 2,
                                  child: FittedBox(
                                    fit: .scaleDown,
                                    child: Text(L.of(context).selected(selected), maxLines: 1),
                                  ),
                                ),
                              // the Exercises tab's own ⋯ (#827): a new
                              // exercise, and how the list is grouped
                              LibraryOptionsButton(
                                key: WorkoutDetailKeys.libraryOptions,
                                newExerciseKey: WorkoutDetailKeys.newExercise,
                                // Add comes after it: the menu keeps its width
                                trailing: false,
                                onNewExercise: create,
                                // out of the archive an exercise is in the
                                // list under it, to tick (#840)
                                onShowArchived: switch (exercises.archived.isNotEmpty) {
                                  true => () => showArchivedExercises(
                                    context,
                                    // in the list to tick: no search or
                                    // filter it fails stands in the way
                                    onUnarchived: (exercise) => showUnarchived(exercises, _searchController, exercise),
                                  ),
                                  false => null,
                                },
                                // a search lists by match whatever the
                                // grouping: over one, a grouping picked
                                // would look as if it did nothing
                                onGrouped: _searchController.clear,
                              ),
                              Flexible(
                                flex: 3,
                                // as tall as it was in the 40pt row; the
                                // icon buttons are what the 48 is for
                                child: Padding(
                                  padding: const .symmetric(vertical: 4),
                                  child: PrimaryButton.shrunk(
                                    key: WorkoutDetailKeys.addExerciseButton,
                                    child: Center(
                                      // its label's width, not the room on offer
                                      widthFactor: 1,
                                      // gives way at the largest text sizes
                                      // rather than running out of the card
                                      child: FittedBox(fit: .scaleDown, child: Text(add, maxLines: 1)),
                                    ),
                                    onPressed: () async {
                                      widget.onAddExercises(exercises.selected);
                                      Navigator.pop(context);
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    // the whole of the height is the row's: the house
                    // minimum tap target, for the icon buttons
                    padding: const .symmetric(horizontal: 8),
                    height: 48,
                    borderRadius: const .all(.circular(12)),
                  ),
                ),
                exercises: exercises,
                backgroundColor: color,
                searchController: _searchController,
                focusNode: _focusNode,
                onCreateExercise: create,
                onExerciseSelected: (exercise, _) {
                  if (exercises.hasSelected(exercise)) {
                    exercises.deselect(exercise);
                  } else {
                    exercises.select(exercise);
                  }
                },
              ),
            ),
          ),
        );
      },
    ).then<void>(
      (_) {
        // let the close animation finish before the list visibly resets
        Future.delayed(
          const Duration(milliseconds: 100),
          () {
            allExercises
              ..unselectAll()
              ..clearFilters();
            // the search too: the controller is this State's and outlives the
            // dialog, so the next Add exercises opened on the last one's text
            if (mounted) _searchController.clear();
          },
        );
      },
    );
  }
}

/// The strip of photos above the exercise list.
///
/// Sizes from the space it is handed rather than the window: this also renders
/// inside a two-pane detail, where the pane is a fraction of the width the
/// window reports.
///
/// One scrolling row covers every case. A `PageView` used to hold the extra
/// photos, which on a tablet meant a single 613pt-tall image with nothing on
/// screen saying a second one existed. Here the next photo is always visibly
/// cut off, which is the whole affordance.
class _Media extends StatelessWidget {
  final List<WorkoutImage> images;
  final void Function(int index) onTapImage;
  final Future<void> Function(WorkoutImage) onDeleteImage;

  const new({
    required this.images,
    required this.onTapImage,
    required this.onDeleteImage,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = switch (constraints.hasBoundedWidth) {
          true => constraints.maxWidth,
          false => MediaQuery.sizeOf(context).width,
        };

        // a photo scaling with the pane forever is what made this 613pt tall on
        // an iPad; past a point extra width should buy another photo, not a
        // bigger one
        final itemWidth = switch (images.length) {
          1 => min(available - _mediaGutter * 2, _maxImageWidth),
          // held back from the full width so the next photo peeks
          _ => min((available - _mediaGutter * 2) * .9, _maxImageWidth),
        };
        final height = itemWidth * 9 / 16;

        return SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: .horizontal,
            padding: const .symmetric(horizontal: _mediaGutter),
            itemCount: images.length,
            separatorBuilder: (_, _) => const SizedBox(width: _mediaGutter),
            itemBuilder: (_, index) {
              final image = images[index];
              return _Image(
                image: image,
                width: itemWidth,
                height: height,
                key: ValueKey(image.id),
                onTapImage: () => onTapImage(index),
                onDeleteImage: () async => await onDeleteImage(image),
              );
            },
          ),
        );
      },
    );
  }
}

/// Keeps a photo to a sensible size once the pane is wide enough that 16:9
/// would otherwise swallow the screen.
const _maxImageWidth = 500.0;

const _mediaGutter = 8.0;

class _Image extends StatefulWidget {
  final WorkoutImage image;
  final double width;
  final double height;
  final VoidCallback onTapImage;
  final AsyncCallback onDeleteImage;

  const new({
    super.key,
    required this.image,
    required this.width,
    required this.height,
    required this.onTapImage,
    required this.onDeleteImage,
  });

  @override
  State<_Image> createState() => _ImageState();
}

class _ImageState extends State<_Image> with LoadingState<_Image> {
  @override
  Widget build(BuildContext context) {
    final L(:removePhoto) = L.of(context);
    final self = GestureDetector(
      onTap: widget.onTapImage,
      child: Container(
        width: widget.width,
        height: widget.height,
        key: widget.key,
        decoration: BoxDecoration(
          borderRadius: .circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        clipBehavior: .antiAlias,
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: AppImage(
            url: widget.image.link,
            bytes: widget.image.bytes,
            fit: .cover,
          ),
        ),
      ),
    );
    return switch (Theme.of(context).platform) {
      .iOS || .macOS => CupertinoContextMenu(
        enableHapticFeedback: true,
        actions: [
          CupertinoContextMenuAction(
            onPressed: () async {
              Navigator.of(context, rootNavigator: true).pop();
              await _onTap();
            },
            isDefaultAction: true,
            isDestructiveAction: true,
            trailingIcon: Icons.delete_outline_outlined,
            child: Text(removePhoto),
          ),
        ],
        child: self,
      ),
      _ => Stack(
        children: [
          self,
          Positioned(
            top: 4,
            right: 4,
            child: ValueListenableBuilder<bool>(
              valueListenable: loader,
              builder: (_, loading, child) {
                const double buttonSize = 32;
                const double iconSize = 20;
                const color = Colors.black54;

                const loader = SizedBox(
                  key: ValueKey<String>('spinner'),
                  width: iconSize,
                  height: iconSize,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                );

                const closeIcon = Icon(
                  Icons.close_rounded,
                  key: ValueKey<String>('close'),
                  size: iconSize,
                  color: color,
                );
                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, animation) {
                    final rotate = Tween<double>(begin: 0.15, end: 0.0).animate(animation);
                    return FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(
                        scale: Tween<double>(begin: 0.85, end: 1.0).animate(animation),
                        child: RotationTransition(
                          turns: rotate,
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: Container(
                    key: ValueKey<bool>(loading),
                    width: buttonSize,
                    height: buttonSize,
                    decoration: BoxDecoration(
                      shape: .circle,
                      color: Colors.white.withValues(alpha: .5),
                    ),
                    child: Material(
                      type: .transparency,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _onTap,
                        child: Center(
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            child: loading ? loader : closeIcon,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    };
  }

  Future<void> _onTap() async {
    startLoading();
    try {
      await widget.onDeleteImage();
    } finally {
      stopLoading();
    }
  }
}

const _dropIndicatorHeight = 16.0;

const _divider = Divider(
  height: _dropIndicatorHeight,
  thickness: 2,
  indent: 8,
  endIndent: 8,
);

class NewWorkoutHeader extends StatelessWidget {
  final VoidCallback openWorkoutSheet;

  /// Logs a workout that already happened (#530), from a button beside the
  /// empty one's. Without it the empty one has the row to itself.
  final VoidCallback? onLogPastWorkout;

  const new({
    super.key,
    required this.openWorkoutSheet,
    this.onLogPastWorkout,
  });

  @override
  Widget build(BuildContext context) {
    final start = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _buttonHeight),
      child: _start(context),
    );
    // Pinned at its own height, not a fixed one: at 40pt flat the label was
    // cut top and bottom at the largest text sizes (#704). The header is as
    // tall as its label, wrapped, and 40pt whenever that is enough.
    return PinnedHeaderSliver(
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Padding(
          padding: const .symmetric(horizontal: 8, vertical: 4),
          child: switch (onLogPastWorkout) {
            VoidCallback log => Row(
              spacing: 8,
              children: [
                Expanded(child: start),
                PrimaryButton.shrunk(
                  key: WorkoutDetailKeys.logPastWorkout,
                  tooltip: L.of(context).logPastWorkout,
                  backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
                  onPressed: log,
                  child: const Icon(Icons.more_time_rounded, size: 18),
                ),
              ],
            ),
            null => start,
          },
        ),
      ),
    );
  }

  /// The button at ordinary text sizes: the 40pt the header always was, less
  /// its padding.
  static const _buttonHeight = 32.0;

  /// Twice its size is the most the label takes: three lines of a phone at
  /// worst, where the largest sizes asked for seven.
  static const _labelScale = 2.0;

  Widget _start(BuildContext context) {
    return PrimaryButton.wide(
      key: WorkoutDetailKeys.startNewWorkout,
      onPressed: () => _startWorkout(context),
      child: Center(
        child: Selector<Workouts, bool>(
          selector: (_, provider) => provider.hasActiveWorkout,
          builder: (_, hasActiveWorkout, _) {
            return switch (hasActiveWorkout) {
              true => Text(L.of(context).goToWorkout),
              // the label says "new", and the plus says it again without a
              // verb — the same pairing the template button next door uses
              false => Row(
                mainAxisSize: .min,
                children: [
                  const Icon(Icons.add_rounded, size: 18),
                  // Wraps at a large text size, and the header grows with
                  // it (#704), rather than run past the button (#701). Up
                  // to a point: the header is pinned, and what it takes the
                  // list under it never gets back.
                  Flexible(
                    child: WholeWords(L.of(context).startNewWorkout, textAlign: .center, maxScale: _labelScale),
                  ),
                ],
              ),
            };
          },
        ),
      ),
    );
  }

  Future<void> _startWorkout(BuildContext context) async {
    final Workouts(:startWorkout, :hasActiveWorkout) = Workouts.of(context);

    if (!hasActiveWorkout) {
      startWorkout(source: .blank, name: L.of(context).defaultWorkoutName());
    }

    openWorkoutSheet();
  }
}

class ActiveWorkoutSheet extends StatefulWidget {
  final Workouts workouts;
  final double closingThreshold;
  final Future<void> Function(Iterable<Media>, {required int startingIndex, String? workoutId})? onTapImage;

  /// Opens the program a program session's workout belongs to, from the mark
  /// in its header; the sheet's route decides how.
  final void Function(Program)? onOpenProgram;

  const new({
    super.key,
    required this.workouts,
    this.closingThreshold = .25,
    this.onTapImage,
    this.onOpenProgram,
  });

  @override
  State<ActiveWorkoutSheet> createState() => _ActiveWorkoutSheetState();
}

class _ActiveWorkoutSheetState extends State<ActiveWorkoutSheet> {
  final _sheetController = DraggableScrollableController();
  bool _isClosing = false;

  /// Holds the sheet still while the finish dialog is up: the finish drops
  /// unticked sets in place, and the sheet would show them going behind the
  /// closing dialog. Let go only when the dialog closes on "one more set".
  final _frozen = SnapshotController();

  final _optionsButtonKey = GlobalKey();
  final _workoutNameController = TextEditingController();
  final _workoutNameFocusNode = FocusNode();

  /// The barbell or machine weight being typed, for the plate calculator's
  /// strip over the keyboard (#132).
  final _plateTarget = ValueNotifier<_PlateTarget?>(null);

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetChanged);
    _finishAtLastSetRequested.addListener(_offerFinishAtLastSet);
    // a program's constraint and what the user goes easy on shape the
    // replacements, whichever way the session started (#593)
    if (planShown(context, widget.workouts.activeWorkout?.programId)) GoEasy.of(context).ensure();
    // asked for before the sheet was up: a notification tap on a cold start
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerFinishAtLastSet());
  }

  /// The sheet raises the idle offer itself, once it is on screen, so the
  /// dialog can never open under it.
  void _offerFinishAtLastSet() {
    if (!mounted || !_finishAtLastSetRequested.value) return;
    _finishAtLastSetRequested.value = false;
    offerFinishAtLastSet(context, widget.workouts);
  }

  @override
  void dispose() {
    _sheetController.removeListener(_onSheetChanged);
    _sheetController.dispose();
    _finishAtLastSetRequested.removeListener(_offerFinishAtLastSet);

    _plateTarget.dispose();
    _frozen.dispose();
    _workoutNameController.dispose();
    _workoutNameFocusNode.dispose();

    super.dispose();
  }

  /// Puts [picked] in [slot]'s place (#349, #354). In a program's workout, a
  /// replace — not an open slot's swap, which is the slot's to vary — asks
  /// whether it reaches the program's sessions, when one of them holds the
  /// exercise; the rule that grows it moves with it.
  Future<void> _replace(WorkoutExercise slot, Exercise picked, {required bool suggested, Program? program}) async {
    final analytics = Analytics.of(context);
    final templates = Templates.of(context);
    final programs = Programs.of(context);
    final from = slot.exercise;
    await widget.workouts.replaceExercise(slot, picked);

    if (slot.pattern != null) {
      analytics.exerciseReplaced(scope: .slot, suggested: suggested);
      return;
    }
    final held = switch (program) {
      final Program program =>
        program.sessions
            .map(templates.lookup)
            .nonNulls
            .any((session) => session.any((each) => each.exercise.id == from.id)),
      null => false,
    };
    if (program != null && held && !mounted) return;
    final inProgram = switch ((program, held)) {
      (final Program program, true) => await askReplaceInProgram(
        context,
        program: program.name,
        from: from.name,
        to: picked.name,
      ),
      _ => false,
    };
    if (inProgram && program != null) {
      await programs.replaceExercise(program, from: from.id, to: picked.id);
      if (mounted) await _seedBase(program, from: from, to: picked);
    }
    analytics.exerciseReplaced(
      scope: switch (inProgram) {
        true => .program,
        false => .today,
      },
      suggested: suggested,
    );
  }

  /// The rule moved to [to] with the replace, but the base stayed with [from]
  /// (#354): when [from] had one and [to] has none, asks where [to] starts —
  /// suggesting from the user's own recent sets of it, as a test session
  /// would (a share-of-max rule takes 90% of the best estimated max; a working
  /// weight, the heaviest working set). Skipped, the program's first session
  /// of it sets the base, as it would have.
  Future<void> _seedBase(Program program, {required Exercise from, required Exercise to}) async {
    final programs = Programs.of(context);
    final exercises = Exercises.of(context);
    final rule = programs.lookup(program.id!)?.rules[to.id];
    if (!hasWeightBase(rule)) return;
    final bases = programs.currentBasesOf(program.id!);
    if (!bases.containsKey(from.id) || bases.containsKey(to.id)) return;

    final history = await exercises.getExerciseHistory(to, pageSize: 10);
    final sets = [for (final act in history) ...act];
    final suggested = suggestedBase(rule, sets);
    if (!mounted) return;
    final value = await showProgramBaseEditor(context, exercise: to, rule: rule, value: suggested, seeding: true);
    if (value != null) await programs.setBase(program, exerciseId: to.id, value: value);
  }

  void _onSheetChanged() {
    // when dragged to minimum size, dismiss the route
    if (_sheetController.size <= widget.closingThreshold && !_isClosing) {
      _isClosing = true;
      Navigator.of(context).pop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final workouts = Workouts.of(context);

    if (workouts.activeWorkout?.name case String name when name.isNotEmpty) {
      if (name != _workoutNameController.text) {
        _workoutNameController.text = name;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :scaffoldBackgroundColor, :textTheme, :platform) = Theme.of(context);
    final l = L.of(context);
    final workouts = widget.workouts;
    // gone from under the open sheet with the session it belonged to (#671):
    // the route takes the sheet down, and until it does there is nothing to
    // draw
    final active = workouts.activeWorkout;
    if (active == null) return const SizedBox.shrink();
    // a program's session (#349): its plan under each exercise, and a lighter
    // cycle said once at the top; a coach's program runs under Your coach
    // alone (#593)
    final planned = programIdShown(context, active.programId, listen: true);
    final programs = Programs.watch(context);
    final program = switch ((planned, active.programId)) {
      (true, final String id) => programs.lookup(id),
      _ => null,
    };
    // what the session is for, in the program's words: a one-set session
    // would otherwise look like a mistake
    final sessionNote = switch ((program, active.templateId)) {
      (Program(), final String id) => switch (Templates.watch(context).lookup(id)?.note) {
        final String note when note.trim().isNotEmpty => note,
        _ => null,
      },
      _ => null,
    };
    final lighter = switch (program) {
      final Program program =>
        programs.position(program, now: DateTime.now(), firstWeekday: firstWeekdayOf(context)).lighter,
      null => false,
    };

    return DraggableScrollableSheet(
      initialChildSize: 1.0,
      minChildSize: 0.2,
      maxChildSize: 1.0,
      snap: true,
      snapSizes: const [0.5, 1.0],
      controller: _sheetController,
      expand: false,
      builder: (context, scrollController) {
        final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
        return AnimatedPadding(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: bottomInset),
          // the header's rounded corners are the sheet's: what scrolls under
          // it — a superset's rail (#159), a highlighted row — must not show
          // through them
          child: SnapshotWidget(
            controller: _frozen,
            mode: .permissive,
            child: _PlatesScope(
              target: _plateTarget,
              child: Column(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: const .vertical(top: .circular(12)),
                      child: _LiveRecordsScope(
                        child: PreviousScope(
                          templateId: active.templateId,
                          child: WorkoutDetail(
                            controller: scrollController,
                            exercises: active,
                            programId: active.programId,
                            workoutImages: active.images?.values,
                            onTapImage: widget.onTapImage,
                            workoutId: active.id,
                            onDragExercise: workouts.append,
                            onSwapExercise: workouts.swap,
                            allowsCompletingSet: true,
                            onAddSet: workouts.addSet,
                            onNoteChanged: workouts.setNote,
                            onRemoveSet: workouts.removeSet,
                            onAddDrop: (exercise, set) => _addActiveDrop(context, exercise, set),
                            onSetType: workouts.setSetType,
                            onSetRpe: workouts.setRpe,
                            onSetSides: workouts.setSides,
                            onAddWarmups: workouts.addWarmups,
                            offersDefaultRest: true,
                            onRemoveExercise: workouts.removeExercise,
                            onGroup: workouts.group,
                            onLeaveGroup: workouts.leaveGroup,
                            showsPlan: planned,
                            onReplaceExercise: (slot, picked, {required suggested}) {
                              return _replace(slot, picked, suggested: suggested, program: program);
                            },
                            slivers: [
                              if (sessionNote case final String note)
                                SliverToBoxAdapter(child: SessionNote(note: note)),
                              if (lighter) SliverToBoxAdapter(child: LighterWeekNote(deload: program?.deload)),
                              if (active.note case String note)
                                SliverToBoxAdapter(
                                  child: WorkoutNote(note: note, onChanged: workouts.setWorkoutNote),
                                ),
                            ],
                            onTapExercise: (exercise) => showExerciseDetailDialog(context, exercise),
                            onAddExercises: (exercises) async {
                              final workouts = Workouts.of(context);
                              for (final each in exercises.toList()) {
                                await Future.delayed(
                                  const Duration(milliseconds: 2),
                                  () => workouts.startExercise(each),
                                );
                              }
                            },
                            onDeleteImage: (image) {
                              return showDeleteImageDialog(
                                context,
                                active,
                                image,
                                onDeleted: (context) async {
                                  Navigator.of(context, rootNavigator: true).pop();
                                  await Workouts.of(context).detachImageFromActiveWorkout(image);
                                },
                              );
                            },
                            appBar: SliverPersistentHeader(
                              pinned: true,
                              // grows with the clock and the name (#769)
                              delegate: FixedHeightHeaderDelegate.following(
                                context,
                                height: 40,
                                text: textTheme.titleSmall,
                                // less than a header's usual share: the
                                // clock, the name and Finish are one line,
                                // and at twice their size a 320pt phone had
                                // no room left for the name
                                maxTextScale: 1.5,
                                backgroundColor: scaffoldBackgroundColor,
                                borderRadius: const BorderRadius.only(
                                  topRight: Radius.circular(12),
                                  topLeft: Radius.circular(12),
                                ),
                                // One row, not a stack. The name used to be a fixed 180pt box
                                // centred over the whole bar, which held until the elapsed
                                // clock gained an hour field: `01:12:30` grew right, the
                                // centred box did not move, and the two met with no gap at all
                                // — `01:12:30mar, sept 15, de madrugac`. Laying the three out
                                // in sequence means the name takes what is left and can never
                                // be reached, and it gains the width a wide screen offers
                                // instead of staying at 180.
                                child: SizedBox(
                                  height: 40,
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    spacing: 8,
                                    children: [
                                      if (workouts.activeWorkout?.start case DateTime start)
                                        Row(
                                          spacing: 4,
                                          children: [
                                            Container(
                                              key: _optionsButtonKey,
                                              child: PrimaryButton.shrunk(
                                                key: WorkoutDetailKeys.options,
                                                // quiet: the accent fill belongs to Finish,
                                                // the one primary action on this bar
                                                child: Icon(
                                                  switch (platform) {
                                                    .iOS || .macOS => Icons.more_horiz_rounded,
                                                    _ => Icons.more_vert_rounded,
                                                  },
                                                  semanticLabel: L.of(context).workoutOptions,
                                                ),
                                                onPressed: () {
                                                  showMenu<_WorkoutOption>(
                                                    context: context,
                                                    position: _optionsButtonKey.position(),
                                                    items: _options(context).map(
                                                      (option) {
                                                        return PopupMenuItem<_WorkoutOption>(
                                                          value: option,
                                                          onTap: _workoutOptionCallback(context, option),
                                                          child: Row(
                                                            spacing: 6,
                                                            children: [
                                                              Icon(_workoutOptionIcon(option)),
                                                              Text(_workoutOptionCopy(l, option, active)),
                                                            ],
                                                          ),
                                                        );
                                                      },
                                                    ).toList(),
                                                  );
                                                },
                                              ),
                                            ),
                                            // paused (#134): the way back sits beside the
                                            // stopped clock, where the eye goes to check it
                                            if (workouts.isPaused)
                                              PrimaryButton.shrunk(
                                                key: WorkoutDetailKeys.resume,
                                                tooltip: l.resumePausedWorkout,
                                                onPressed: workouts.resume,
                                                child: const Icon(Icons.play_arrow_rounded),
                                              ),
                                            WorkoutTimer(
                                              key: WorkoutDetailKeys.timer,
                                              start: workouts.clockStart ?? start,
                                              pausedAt: workouts.pausedAt,
                                              style: textTheme.titleSmall?.copyWith(
                                                // stopped, it steps back from the accent
                                                color: workouts.isPaused
                                                    ? colorScheme.onSurfaceVariant
                                                    : colorScheme.tertiary,
                                                // the preset's display face carries the
                                                // numbers worth a shout
                                                fontFamily: textTheme.headlineMedium?.fontFamily,
                                                // ticks every second; keep the digits from
                                                // jostling the row as they change
                                                fontFeatures: const [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          ],
                                        ),
                                      Expanded(
                                        child: Semantics(
                                          label: L.of(context).workoutName,
                                          textField: true,
                                          child: TextField(
                                            inputFormatters: [
                                              LengthLimitingTextInputFormatter(18),
                                            ],
                                            selectionControls: context.platformSpecificSelectionControls(),
                                            focusNode: _workoutNameFocusNode,
                                            textCapitalization: TextCapitalization.words,
                                            textAlign: TextAlign.center,
                                            controller: _workoutNameController,
                                            style: textTheme.titleSmall,
                                            decoration: const InputDecoration.collapsed(hintText: ''),
                                            onEditingComplete: () {
                                              final text = _workoutNameController.text.trim();
                                              final name = switch (text.isEmpty) {
                                                true =>
                                                  workouts.activeWorkout?.name?.trim() ??
                                                      L.of(context).defaultWorkoutName(),
                                                false => text.trim(),
                                              };
                                              workouts.renameWorkout(name);
                                              _workoutNameFocusNode.unfocus();
                                            },
                                            onTapOutside: (_) {
                                              _workoutNameFocusNode.unfocus();
                                            },
                                          ),
                                        ),
                                      ),
                                      // a program's session: the program it is from
                                      if (widget.onOpenProgram case final open?)
                                        PartOfProgram(programId: active.programId, onOpen: open, size: 18),
                                      if (workouts.hasActiveWorkout)
                                        PrimaryButton.shrunk(
                                          key: WorkoutDetailKeys.finishWorkout,
                                          onPressed: () async {
                                            _frozen.allowSnapshotting = true;
                                            await showFinishWorkoutDialog(context, workouts);
                                            // still the same workout, unfinished: back to it, live
                                            if (mounted && workouts.activeWorkout?.end == null) {
                                              _frozen.allowSnapshotting = false;
                                            }
                                          },
                                          child: Text(L.of(context).finish),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  _PlatesBar(target: _plateTarget),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Photos live in the server's bucket, so there is nowhere to put one
  /// without an account — the option is absent rather than dead.
  /// Pausing is opt-in (#134): off, the option was never built.
  Iterable<_WorkoutOption> _options(BuildContext context) {
    final anonymous = Auth.of(context).isAnonymous;
    final pauses = Preferences.of(context).isOn(.pauseWorkout);
    return _WorkoutOption.values.where(
      (option) => switch (option) {
        .editImage => !anonymous,
        // absent at the pause limit rather than dead (Resume always shows)
        .pause => pauses && (widget.workouts.isPaused || widget.workouts.canPause),
        .editName || .editNote => true,
      },
    );
  }

  String _workoutOptionCopy(L l, _WorkoutOption option, Workout workout) {
    return switch (option) {
      .editImage => l.addPhoto,
      .editName => l.editWorkoutName,
      .editNote => switch (workout.note) {
        String _ => l.editWorkoutNote,
        null => l.addWorkoutNote,
      },
      .pause => widget.workouts.isPaused ? l.resumePausedWorkout : l.pauseWorkout,
    };
  }

  IconData _workoutOptionIcon(_WorkoutOption option) {
    return switch (option) {
      .editImage => Icons.photo_camera,
      .editName => Icons.edit_rounded,
      .editNote => Icons.edit_note_rounded,
      .pause => widget.workouts.isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
    };
  }

  FutureOr<void> Function() _workoutOptionCallback(BuildContext context, _WorkoutOption option) {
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
                _attachImage(context, () => captureAndCropPhoto(context, cropImage));
              },
              icon: const Icon(Icons.camera_alt_rounded),
            ),
          BottomMenuAction(
            title: chooseFromGallery,
            onPressed: () {
              pop();
              _attachImage(context, () => pickAndCropGalleryImage(context, cropImage));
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
      .editName => () {
        _workoutNameFocusNode.requestFocus();
        _workoutNameController.selectAllText();
      },
      .editNote => () {
        final workouts = widget.workouts;
        return editWorkoutNote(context, workouts.activeWorkout?.note, workouts.setWorkoutNote);
      },
      .pause => switch (widget.workouts.isPaused) {
        true => widget.workouts.resume,
        false => () => pauseActiveWorkout(context),
      },
    };
  }

  Future<void> _attachImage(BuildContext context, Future<LocalImage?> Function() getImage) async {
    final workouts = Workouts.of(context);
    final localImage = await getImage();
    if (localImage != null) {
      workouts.attachImageToActiveWorkout(localImage);
    }
  }
}

/// What [WorkoutDetail] decided once of the workout it shows (#593): whether
/// its program's plan shows ([planShown]), and which program that is. Its
/// rests, set types and replacements read it here, never off the active
/// workout — a template's editor is not the session under way.
class _Plan extends InheritedWidget {
  final bool shown;
  final String? programId;

  const new({required this.shown, required this.programId, required super.child});

  /// The plan of the [WorkoutDetail] above [context]; none outside one.
  static ({bool shown, String? programId}) of(BuildContext context, {bool listen = false}) {
    final plan = switch (listen) {
      true => context.dependOnInheritedWidgetOfExactType<_Plan>(),
      false => context.getInheritedWidgetOfExactType<_Plan>(),
    };
    return (shown: plan?.shown ?? false, programId: plan?.programId);
  }

  @override
  bool updateShouldNotify(_Plan old) => old.shown != shown || old.programId != programId;
}

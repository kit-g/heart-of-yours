part of 'exercises.dart';

/// The user's archived exercises. On a page wide enough for two, the one
/// picked opens beside the list, as in the library (#718).
class ExerciseArchive extends StatefulWidget {
  final void Function(Exercise, TapDownDetails?) onExercise;

  /// The exercise open beside the list.
  final String? selectedId;

  /// Its page, beside the list; absent for none.
  final Widget? detail;

  /// The way back, where the archive is the tab's page rather than one pushed
  /// over it.
  final Widget? leading;

  /// Into the workout under way, where the archive is the tab's page on a
  /// tablet: its button stays, as on the library it took the place of.
  final VoidCallback? onOpenActiveWorkout;

  /// Hears that the archive, having held something while this page was up,
  /// holds nothing: emptied from elsewhere, as by a picker's archive over the
  /// page (#840) or a sync. The route's way off a page with nothing to show.
  final VoidCallback? onEmptied;

  const new({
    super.key,
    required this.onExercise,
    this.selectedId,
    this.detail,
    this.leading,
    this.onOpenActiveWorkout,
    this.onEmptied,
  });

  @override
  State<ExerciseArchive> createState() => _ExerciseArchiveState();
}

class _ExerciseArchiveState extends State<ExerciseArchive> {
  /// Whether the page has shown an exercise: a library still loading is an
  /// archive not read yet, not one emptied.
  var _held = false;

  @override
  Widget build(BuildContext context) {
    final ExerciseArchive(:onExercise, :selectedId, :detail, :leading, :onOpenActiveWorkout) = widget;
    final L(:archivedExercises) = L.of(context);
    final archived = Exercises.watch(context).archived.toList();
    switch ((archived.isNotEmpty, _held)) {
      case (true, _):
        _held = true;
      case (false, true):
        _held = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onEmptied?.call();
        });
      case (false, false):
        break;
    }
    final preferences = Preferences.watch(context);
    final goEasy = goEasyOn(context);
    Widget list({required bool rounded}) => Scaffold(
      appBar: AppBar(
        leading: leading,
        title: Text(archivedExercises),
      ),
      body: ListView.builder(
        itemBuilder: (_, index) {
          final each = archived[index];
          return ExerciseItem(
            exercise: each,
            preferences: preferences,
            goEasy: goEasy,
            selected: false,
            highlighted: each.id == selectedId,
            rounded: rounded,
            onExerciseSelected: onExercise,
          );
        },
        itemCount: archived.length,
      ),
    );
    return switch (LayoutProvider.of(context)) {
      .compact => list(rounded: false),
      // nothing picked, the list has the page; a pick opens beside it
      .wide => Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => MasterDetail(
              masterWidth: (width) => width * 2 / 5,
              // alone and centred, its rows stand clear of the page's edges
              master: list(rounded: detail == null && MasterDetail.centres(constraints.maxWidth)),
              detail: detail,
            ),
          ),
        ),
        floatingActionButton: switch (onOpenActiveWorkout) {
          final VoidCallback open => WorkoutTimerFloatingButton(onPressed: open),
          null => null,
        },
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      ),
    };
  }
}

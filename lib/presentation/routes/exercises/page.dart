part of 'exercises.dart';

class ExercisesPage extends StatefulWidget {
  final void Function(Exercise, TapDownDetails?) onExercise;
  final String? selectedId;
  final Widget? detail;
  final VoidCallback onShowArchived;
  final VoidCallback onOpenActiveWorkout;

  /// The way back, where the library is pushed over another tab rather than
  /// being the tab itself.
  final Widget? leading;

  const new({
    super.key,
    required this.onExercise,
    this.selectedId,
    this.detail,
    required this.onShowArchived,
    required this.onOpenActiveWorkout,
    this.leading,
  });

  @override
  State<ExercisesPage> createState() => _ExercisesPageState();
}

class _ExercisesPageState extends State<ExercisesPage> {
  final _focusNode = FocusNode();
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _focusNode.dispose();
    _searchController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(scaffoldBackgroundColor: backgroundColor, :platform) = Theme.of(context);
    final exercises = Exercises.watch(context);
    final L(exercises: exCopy, :exerciseOptions) = L.of(context);
    final layout = LayoutProvider.of(context);
    Widget list({required bool rounded}) => ExercisePicker(
      // the library, not a picker: no recently done above it
      showsRecent: false,
      appBar: SliverAppBar(
        scrolledUnderElevation: 0,
        backgroundColor: backgroundColor,
        leading: widget.leading,
        pinned: true,
        expandedHeight: 80.0,
        flexibleSpace: FlexibleSpaceBar(
          title: Text(L.of(context).exercises),
          centerTitle: true,
        ),
        actions: [
          // a Builder for the button's own context: the options menu hangs
          // off the button
          Builder(
            builder: (button) => IconButton(
              tooltip: exerciseOptions,
              onPressed: () {
                _onExerciseOptions(
                  button,
                  onShowArchived: widget.onShowArchived,
                  hasArchived: exercises.archived.isNotEmpty,
                );
              },
              icon: Icon(
                switch (platform) {
                  .iOS || .macOS => Icons.more_horiz_rounded,
                  _ => Icons.more_vert_rounded,
                },
              ),
            ),
          ),
        ],
      ),
      exercises: exercises,
      searchController: _searchController,
      focusNode: _focusNode,
      backgroundColor: backgroundColor,
      onExerciseSelected: widget.onExercise,
      highlightedName: widget.selectedId,
      // the search that found nothing is the name the new one most likely
      // has; created, it is what that search finds (#529)
      onCreateExercise: (name) => showNewExerciseDialog(context, name: name),
      rounded: rounded,
    );

    return Scaffold(
      body: SafeArea(
        child: switch (layout) {
          .compact => list(rounded: false),
          // nothing picked, the list has the page; a pick opens beside it
          .wide => LayoutBuilder(
            builder: (context, constraints) => MasterDetail(
              masterWidth: (width) => width * 2 / 5,
              // alone and centred, its rows stand clear of the page's edges
              master: list(rounded: widget.detail == null && MasterDetail.centres(constraints.maxWidth)),
              detail: widget.detail,
            ),
          ),
        },
      ),
      floatingActionButton: WorkoutTimerFloatingButton(
        onPressed: widget.onOpenActiveWorkout,
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
    );
  }
}

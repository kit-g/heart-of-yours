part of 'exercises.dart';

/// The archived exercises, over a picker (#840): each with the way out of the
/// archive, which is the way into the picker under this. The Exercises tab
/// has a page for them; a picker is a dialog, and with the tab switched off
/// (#608) the only list of exercises there is, so the archive comes to it.
///
/// Closes itself once nothing is archived.
Future<void> showArchivedExercises(BuildContext context) {
  return showDialog<void>(context: context, builder: (_) => const _ArchivedExercises());
}

class _ArchivedExercises extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final archived = Exercises.watch(context).archived.toList();

    Future<void> unarchive(Exercise exercise) async {
      final exercises = Exercises.of(context);
      final messenger = ScaffoldMessenger.of(context);
      final page = ModalRoute.of(context);
      try {
        await exercises.unarchive(exercise);
        // the last one out: an empty archive has nothing to show
        if (exercises.archived.isEmpty) popIfCurrent(page);
      } catch (e, s) {
        unawaited(reportToSentry(e, stacktrace: s));
        messenger.snack(l.exerciseUnarchiveFailed(exercise.name));
      }
    }

    return Center(
      child: ConstrainedBox(
        // a list of names, at a dialog's width
        constraints: const BoxConstraints(maxWidth: dialogWidth),
        child: Card(
          color: colorScheme.surfaceContainerLowest,
          child: Column(
            mainAxisSize: .min,
            children: [
              Padding(
                padding: const .symmetric(horizontal: 8),
                child: Row(
                  spacing: 8,
                  children: [
                    IconButton(
                      tooltip: l.close,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(l.archivedExercises, style: textTheme.titleMedium),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const .only(bottom: 8),
                  itemCount: archived.length,
                  itemBuilder: (_, index) {
                    final each = archived[index];
                    return Padding(
                      key: ValueKey(each.id),
                      padding: const .only(left: 16, right: 4, top: 4, bottom: 4),
                      child: Row(
                        spacing: 8,
                        children: [
                          ExerciseBadge(exercise: each),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: .start,
                              children: [
                                Text(each.name),
                                Text(
                                  '${each.target.label(l)} - ${each.category.label(l)}',
                                  style: textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: AppKeys.unarchiveExercise(each.id),
                            tooltip: l.unarchive,
                            onPressed: () => unarchive(each),
                            icon: const Icon(Icons.restore_outlined),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

part of 'exercises.dart';

/// The archived exercises, over a picker (#840): each with the way out of the
/// archive, which is the way into the picker under this. The Exercises tab
/// has a page for them; a picker is a dialog, and with the tab switched off
/// (#608) the only list of exercises there is, so the archive comes to it.
///
/// [onUnarchived] hears of each one taken out, once it is out. Closes itself
/// once nothing is archived, whoever emptied the archive.
Future<void> showArchivedExercises(BuildContext context, {void Function(Exercise)? onUnarchived}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ArchivedExercises(onUnarchived: onUnarchived),
  );
}

/// Makes room in a picker for [exercise], just out of the archive: a search
/// it does not match and filters it fails are dropped, as for one just made,
/// so it is in the list the archive closes onto.
void showUnarchived(Exercises exercises, TextEditingController search, Exercise exercise) {
  bool lists(List<Exercise> found) => found.any((each) => each.id == exercise.id);
  if (!lists(exercises.search('', filters: true))) exercises.clearFilters();
  if (!lists(exercises.search(search.text))) search.clear();
}

class _ArchivedExercises extends StatefulWidget {
  final void Function(Exercise)? onUnarchived;

  const new({this.onUnarchived});

  @override
  State<_ArchivedExercises> createState() => _ArchivedExercisesState();
}

class _ArchivedExercisesState extends State<_ArchivedExercises> {
  /// The exercises on their way out: one is not sent twice.
  final _leaving = ValueNotifier<Set<ExerciseId>>(const {});

  /// What went wrong with the last one, said here: a snack would be drawn on
  /// the page under the dialogs, out of sight.
  final _failure = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _leaving.dispose();
    _failure.dispose();
    super.dispose();
  }

  Future<void> _unarchive(Exercise exercise, String failure) async {
    if (_leaving.value.contains(exercise.id)) return;
    _leaving.value = {..._leaving.value, exercise.id};
    _failure.value = null;
    try {
      await Exercises.of(context).unarchive(exercise);
      widget.onUnarchived?.call(exercise);
    } catch (e, s) {
      unawaited(reportToSentry(e, stacktrace: s));
      if (mounted) _failure.value = failure;
    } finally {
      if (mounted) _leaving.value = {..._leaving.value}..remove(exercise.id);
    }
  }

  /// This dialog's route and nothing else: under another, it goes from
  /// under it.
  void _close() {
    if (!mounted) return;
    switch (ModalRoute.of(context)) {
      case ModalRoute<Object?>(isCurrent: true, :final NavigatorState navigator):
        navigator.pop();
      case final ModalRoute<Object?> route when route.isActive:
        route.navigator?.removeRoute(route);
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final archived = Exercises.watch(context).archived.toList();
    final preferences = Preferences.watch(context);
    // an empty archive has nothing to show: the last one taken out here, or
    // emptied from elsewhere, as by a sync
    if (archived.isEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _close());

    return Center(
      child: ConstrainedBox(
        // a list of names, at a dialog's width
        constraints: const BoxConstraints(maxWidth: dialogWidth),
        child: Card(
          color: colorScheme.surfaceContainerLowest,
          clipBehavior: .antiAlias,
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
              ValueListenableBuilder<String?>(
                valueListenable: _failure,
                builder: (_, failure, _) => switch (failure) {
                  final String failure => Padding(
                    padding: const .symmetric(horizontal: 16, vertical: 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(failure, style: textTheme.bodySmall?.copyWith(color: colorScheme.error)),
                    ),
                  ),
                  null => const SizedBox.shrink(),
                },
              ),
              Flexible(
                child: ValueListenableBuilder<Set<ExerciseId>>(
                  valueListenable: _leaving,
                  builder: (_, leaving, _) => ListView.builder(
                    shrinkWrap: true,
                    padding: const .only(bottom: 8),
                    itemCount: archived.length,
                    itemBuilder: (_, index) {
                      final each = archived[index];
                      return ExerciseItem(
                        key: ValueKey(each.id),
                        exercise: each,
                        preferences: preferences,
                        // a way out of the archive, not a choice of exercise
                        goEasy: false,
                        selected: false,
                        trailing: IconButton(
                          key: AppKeys.unarchiveExercise(each.id),
                          tooltip: l.unarchive,
                          onPressed: switch (leaving.contains(each.id)) {
                            true => null,
                            false => () => _unarchive(each, l.exerciseUnarchiveFailed(each.name)),
                          },
                          icon: const Icon(Icons.restore_outlined),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:heart/core/utils/visual.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Exercise, ExerciseId, Workout;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Says once, where the user is, what became of a create made offline that
/// the account would not take as it was (#917): an exercise whose name it
/// already had, renamed with a number and saved, or one it refused, kept on
/// the device. Below Localizations, so it reaches a [ScaffoldMessenger].
class RefusedCreatesPresenter extends StatefulWidget {
  final Widget child;

  const new({super.key, required this.child});

  @override
  State<RefusedCreatesPresenter> createState() => _RefusedCreatesState();
}

class _RefusedCreatesState extends State<RefusedCreatesPresenter> {
  Exercises? _exercises;

  Workouts? _workouts;

  /// The namer this state gave [_exercises]: a newer state's is not this
  /// one's to clear.
  String Function(String name, int number)? _namer;

  // each listener torn off once, so the one given is the one compared
  late final bool Function(Exercise) _onRefused = _refused;
  late final bool Function(Exercise, {required String from}) _onRenamed = _renamed;
  late final bool Function(ExerciseId) _onNoteRefused = _noteRefused;
  late final bool Function(Exercise) _onEditRefused = _editRefused;
  late final bool Function(Exercise, {required String taken}) _onRenameRefused = _renameRefused;
  late final bool Function(Workout) _onWorkoutRefused = _workoutRefused;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // the app's language, as Localizations resolved it, and again whenever
    // it changes
    final copy = L.of(context);
    final String Function(String, int) namer = copy.exerciseNumberedName;
    _namer = namer;
    _exercises = Exercises.of(context)..numbered = namer;
    _workouts = Workouts.of(context);
    // the listeners after the frame: one set tells what waited for it, and a
    // snack can't be shown while the tree builds
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exercises
        ?..onCreateRefused = _onRefused
        ..onCreateRenamed = _onRenamed
        ..onNoteRefused = _onNoteRefused
        ..onEditRefused = _onEditRefused
        ..onRenameRefused = _onRenameRefused;
      _workouts?.onWorkoutRefused = _onWorkoutRefused;
    });
  }

  @override
  void dispose() {
    // only what this state installed: a newer one may have set its own
    if (_exercises case final exercises?) {
      if (identical(exercises.numbered, _namer)) exercises.numbered = null;
      if (identical(exercises.onCreateRefused, _onRefused)) exercises.onCreateRefused = null;
      if (identical(exercises.onCreateRenamed, _onRenamed)) exercises.onCreateRenamed = null;
      if (identical(exercises.onNoteRefused, _onNoteRefused)) exercises.onNoteRefused = null;
      if (identical(exercises.onEditRefused, _onEditRefused)) exercises.onEditRefused = null;
      if (identical(exercises.onRenameRefused, _onRenameRefused)) exercises.onRenameRefused = null;
    }
    if (_workouts case final workouts? when identical(workouts.onWorkoutRefused, _onWorkoutRefused)) {
      workouts.onWorkoutRefused = null;
    }
    super.dispose();
  }

  /// Shows [text], answering whether it could: one that can't waits in the
  /// model for the next listener.
  bool _say(String Function(L copy) text) {
    if (!mounted) return false;
    final messenger = ScaffoldMessenger.maybeOf(context);
    // a messenger with no screen under it yet (the app starting) has
    // nowhere to show it: it waits, quietly, for one
    if (messenger == null || !_hasScreen(messenger.context)) return false;
    messenger.snack(text(L.of(context)));
    return true;
  }

  /// Whether a [Scaffold] is under [messenger]: what a snack is shown on.
  static bool _hasScreen(BuildContext messenger) {
    var found = false;
    void visit(Element element) {
      if (found) return;
      if (element is StatefulElement && element.state is ScaffoldState) {
        found = true;
        return;
      }
      element.visitChildren(visit);
    }

    messenger.visitChildElements(visit);
    return found;
  }

  bool _refused(Exercise exercise) => _say((copy) => copy.exerciseCreateRefused(exercise.name));

  bool _noteRefused(ExerciseId exerciseId) {
    final name = _exercises?.lookup(exerciseId)?.name;
    if (name == null) return false;
    return _say((copy) => copy.pinnedNoteRefused(name));
  }

  bool _editRefused(Exercise exercise) => _say((copy) => copy.exerciseEditRefused(exercise.name));

  bool _renameRefused(Exercise exercise, {required String taken}) {
    return _say((copy) => copy.exerciseRenameRefused(taken, exercise.name));
  }

  bool _workoutRefused(Workout workout) => _say((copy) => copy.workoutRefused(workout.name ?? copy.workout));

  bool _renamed(Exercise exercise, {required String from}) {
    return _say((copy) => copy.exerciseCreateRenamed(from, exercise.name));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

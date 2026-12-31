import 'package:heart/core/utils/visual.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Exercise, ExerciseId;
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

  /// The namer this state gave [_exercises]: a newer state's is not this
  /// one's to clear.
  String Function(String name, int number)? _namer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // the app's language, as Localizations resolved it, and again whenever
    // it changes
    final copy = L.of(context);
    final String Function(String, int) namer = copy.exerciseNumberedName;
    _namer = namer;
    _exercises = Exercises.of(context)..numbered = namer;
    // the listeners after the frame: one set tells what waited for it, and a
    // snack can't be shown while the tree builds
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exercises
        ?..onCreateRefused = _refused
        ..onCreateRenamed = _renamed
        ..onNoteRefused = _noteRefused
        ..onEditRefused = _editRefused;
    });
  }

  @override
  void dispose() {
    // only what this state installed: a newer one may have set its own
    if (_exercises case final exercises?) {
      if (identical(exercises.numbered, _namer)) exercises.numbered = null;
      if (identical(exercises.onCreateRefused, _refused)) exercises.onCreateRefused = null;
      if (identical(exercises.onCreateRenamed, _renamed)) exercises.onCreateRenamed = null;
      if (identical(exercises.onNoteRefused, _noteRefused)) exercises.onNoteRefused = null;
      if (identical(exercises.onEditRefused, _editRefused)) exercises.onEditRefused = null;
    }
    super.dispose();
  }

  /// Shows [text], answering whether it could: one that can't waits in the
  /// model for the next listener.
  bool _say(String Function(L copy) text) {
    if (!mounted) return false;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return false;
    messenger.snack(text(L.of(context)));
    return true;
  }

  bool _refused(Exercise exercise) => _say((copy) => copy.exerciseCreateRefused(exercise.name));

  bool _noteRefused(ExerciseId exerciseId) {
    final name = _exercises?.lookup(exerciseId)?.name;
    if (name == null) return false;
    return _say((copy) => copy.pinnedNoteRefused(name));
  }

  bool _editRefused(Exercise exercise) => _say((copy) => copy.exerciseEditRefused(exercise.name));

  bool _renamed(Exercise exercise, {required String from}) {
    return _say((copy) => copy.exerciseCreateRenamed(from, exercise.name));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

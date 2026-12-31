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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // the app's language, as Localizations resolved it, and again whenever
    // it changes
    final copy = L.of(context);
    _exercises = Exercises.of(context)..numbered = copy.exerciseNumberedName;
    // the listeners after the frame: one set tells what waited for it, and a
    // snack can't be shown while the tree builds
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _exercises
        ?..onCreateRefused = _refused
        ..onCreateRenamed = _renamed
        ..onNoteRefused = _noteRefused;
    });
  }

  @override
  void dispose() {
    _exercises
      ?..numbered = null
      ..onCreateRefused = null
      ..onCreateRenamed = null
      ..onNoteRefused = null;
    super.dispose();
  }

  /// Shows [text], answering whether it could: one that can't waits in the
  /// model for the next listener.
  bool _say(String Function(L copy) text) {
    if (!mounted) return false;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return false;
    messenger.showSnackBar(SnackBar(content: Text(text(L.of(context)))));
    return true;
  }

  bool _refused(Exercise exercise) => _say((copy) => copy.exerciseCreateRefused(exercise.name));

  bool _noteRefused(ExerciseId exerciseId) {
    final name = _exercises?.lookup(exerciseId)?.name;
    if (name == null) return false;
    return _say((copy) => copy.pinnedNoteRefused(name));
  }

  bool _renamed(Exercise exercise, {required String from}) {
    return _say((copy) => copy.exerciseCreateRenamed(from, exercise.name));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

import 'dart:async';

import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/routes/body/body.dart' show bodyRuns;
import 'package:heart/presentation/navigation/pushes.dart' show coachingSpaceRuns;
import 'package:heart/presentation/routes/coaching/coaching.dart' show closeStoppedSnack, scheduleEditorOpen;
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Tells check-ins whether the server may remind this client at all (#910):
/// Body and Your coach both on. Either off sends every reminder off on the
/// server, owed until it lands; both on again bring back the client's own
/// choice, which the device keeps all along.
class CheckInsPresenter extends StatelessWidget {
  final Widget child;

  const new({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final body = bodyRuns(context, listen: true);
    final allowed = body && Preferences.watch(context).isOn(.yourCoach);
    CheckIns.of(context)
      ..remindersAllowed = allowed
      // a client's own numbers open, and go, only with Body on
      ..valuesAllowed = body
      // a coach's side reads only with Coach people on
      ..coachesAllowed = Preferences.watch(context).isOn(.coachPeople);
    return _ScheduleRefusals(child: child);
  }
}

/// Says a coach's schedule change the server refused, as the refusal lands,
/// wherever the coach is: once, in place of a Stopped with its Undo, which
/// no longer says what is so. The server's copy is back on the page.
class _ScheduleRefusals extends StatefulWidget {
  final Widget child;

  const new({required this.child});

  @override
  State<_ScheduleRefusals> createState() => _ScheduleRefusalsState();
}

class _ScheduleRefusalsState extends State<_ScheduleRefusals> {
  StreamSubscription<String>? _refusals;

  @override
  void initState() {
    super.initState();
    _refusals = CheckIns.of(context).scheduleRefusals.listen((connectionId) {
      if (!mounted) return;
      // its Stopped closes, if up, its Undo no longer so; whatever else is up
      // stays, this behind it
      closeStoppedSnack(connectionId);
      // a coach's, said only while the coaching space runs
      if (!coachingSpaceRuns(Preferences.of(context), Auth.of(context))) return;
      // an editor open on it says so itself, over what a snack would be under
      if (scheduleEditorOpen(connectionId)) return;
      ScaffoldMessenger.maybeOf(context)?.snack(L.of(context).bodyCheckInScheduleFailed);
    });
  }

  @override
  void dispose() {
    unawaited(_refusals?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

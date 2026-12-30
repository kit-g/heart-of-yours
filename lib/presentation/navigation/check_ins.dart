import 'package:heart/presentation/routes/body/body.dart' show bodyRuns;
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
    final allowed = bodyRuns(context, listen: true) && Preferences.watch(context).isOn(.yourCoach);
    CheckIns.of(context).remindersAllowed = allowed;
    return child;
  }
}

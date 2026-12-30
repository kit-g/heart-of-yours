import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Keeps a client's check-in reminders in step with Body (#910): switched
/// off, the app shows nothing of check-ins, and a push about one would be a
/// nag about something that isn't there, so every reminder goes off with it.
/// Turning Body back on leaves them off: the card's switch is the way back.
class CheckInsPresenter extends StatefulWidget {
  final Widget child;

  const new({super.key, required this.child});

  @override
  State<CheckInsPresenter> createState() => _CheckInsPresenterState();
}

class _CheckInsPresenterState extends State<CheckInsPresenter> {
  Preferences? _preferences;
  bool? _on;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final preferences = Preferences.of(context);
    if (identical(preferences, _preferences)) return;
    _preferences?.removeListener(_sync);
    _preferences = preferences..addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    _preferences?.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    final preferences = _preferences;
    if (preferences == null || !preferences.isInitialized) return;
    final on = preferences.isOn(.body);
    if (_on == true && !on) CheckIns.of(context).remindersOff();
    _on = on;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

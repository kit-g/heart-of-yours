import 'package:flutter/widgets.dart';
import 'package:heart_state/heart_state.dart';

/// Whether a page may read from the server now: the token is on the client
/// and the launch's opening reads have settled, what the coaching presenter
/// keys its own read on (#676, #952).
bool remoteLegOpen(BuildContext context) {
  return RemoteAccess.of(context).allowed && (OpeningReads.maybeOf(context)?.settled ?? true);
}

/// A page whose data is the server's, and reads it as it opens (#952). On a
/// cold launch it can open before the token is in, when its read goes
/// nowhere: it then reads once the leg opens, the whole of its read, as if
/// it had just opened. Told by [Auth], which says when a late token is in,
/// and by [OpeningReads], which says when the launch's reads have settled.
mixin ReadsOnceOpen<T extends StatefulWidget> on State<T> {
  VoidCallback? _stop;

  /// [read] now, where the leg is open; where it isn't, once it opens, and
  /// that once. A later call takes over from one still waiting.
  void readOnceOpen(VoidCallback read) {
    _stopWaiting();
    if (remoteLegOpen(context)) return read();
    final signals = Listenable.merge([Auth.of(context), ?OpeningReads.maybeOf(context)]);
    void opened() {
      if (!mounted || !remoteLegOpen(context)) return;
      _stopWaiting();
      read();
    }

    signals.addListener(opened);
    _stop = () => signals.removeListener(opened);
  }

  void _stopWaiting() {
    _stop?.call();
    _stop = null;
  }

  @override
  void dispose() {
    _stopWaiting();
    super.dispose();
  }
}

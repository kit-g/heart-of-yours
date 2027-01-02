import 'package:flutter/widgets.dart';
import 'package:heart_state/heart_state.dart';

/// Whether a page may read from the server now: an account, its token on
/// the client, and no replay holding the leg closed ([RemoteAccess]).
///
/// Not the launch's opening reads (#676): those hold back the session's
/// background reads so the opening page's go first, and a page's own read
/// is what is on screen, the opening page's data when the launch opens on it.
///
/// Open where nothing provides one, as [RemoteAccess] is by default: a page
/// pumped alone keeps its reads.
bool remoteLegOpen(BuildContext context) => Provider.of<RemoteAccess?>(context, listen: false)?.allowed ?? true;

/// A page whose data is the server's, and reads it as it opens (#952). On a
/// cold launch it can open before the token is in, or while a replay holds
/// the leg closed, when its read goes nowhere: it then reads once the leg
/// opens, the whole of its read, as if it had just opened.
///
/// Woken by what says the leg may have opened: [Auth], when a late token is
/// in or the account's copy arrives; [Upsync.opened], when a replay ends;
/// and [OpeningReads], when the launch's reads settle, as a start-up whose
/// token was on time says nothing else.
mixin ReadsOnceOpen<T extends StatefulWidget> on State<T> {
  VoidCallback? _stop;

  /// [read] now, where the leg is open; where it isn't, once it opens, and
  /// that once. A later call takes over from one still waiting.
  void readOnceOpen(VoidCallback read) {
    _stopWaiting();
    if (remoteLegOpen(context)) return read();
    final signals = Listenable.merge([
      ?Provider.of<Auth?>(context, listen: false),
      ?Provider.of<Upsync?>(context, listen: false)?.opened,
      ?OpeningReads.maybeOf(context),
    ]);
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

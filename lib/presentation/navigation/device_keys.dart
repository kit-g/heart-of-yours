import 'dart:async';

import 'package:heart/core/utils/lifecycle.dart';
import 'package:heart/presentation/navigation/pushes.dart';
import 'package:heart/presentation/navigation/router/router.dart' show HeartRouter;
import 'package:heart/presentation/routes/messages/messages.dart' show personName;
import 'package:heart/presentation/widgets/compare_codes.dart';
import 'package:heart/presentation/widgets/recovery_key.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Runs this device's encryption keys (#555) by the push client's rule, with
/// an account and a coaching switch on, and for body numbers too (#910):
/// [keysRun].
///
/// Off, nothing is made and nothing goes over the wire. A switch going off
/// stops it and keeps every key on the device, inert, so turning back on is
/// the same device as before. Back in front, it publishes what didn't reach
/// the server, reads what arrived and restocks single-use keys.
///
/// Another of the account's devices asking to compare a code with this one
/// (#555) opens the comparison over whatever is on screen. So does the other
/// person of a conversation asking to, when the two meet (#763).
///
/// A recovery key made on this device is shown, over whatever is on screen,
/// until the person says they saved it (#764): the app going away while it
/// showed, or before it could, doesn't lose it.
class DeviceKeysPresenter extends StatefulWidget {
  final Widget child;

  const new({super.key, required this.child});

  @override
  State<DeviceKeysPresenter> createState() => _DeviceKeysPresenterState();
}

class _DeviceKeysPresenterState extends State<DeviceKeysPresenter> {
  Preferences? _preferences;
  Auth? _auth;

  /// A sign-in from an anonymous session keeps the server closed until its
  /// store is replayed: keys start once it opens. Only its opening is
  /// listened to: it also speaks at a sign-out, while the account is still
  /// there to start keys for (#734).
  Upsync? _upsync;
  OpeningReads? _opening;
  late final AppReturns _lifecycle;

  /// The account keys run for, or null while they don't.
  String? _running;

  DeviceApproval? _approval;
  DeviceKeys? _keys;

  /// The last comparison asked for that a sheet showed: closed while it
  /// finishes, it isn't shown again.
  String? _shown;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppReturns(
      _onReturn,
      onShow: () => _approval?.inFront = true,
      onHide: () => _approval?.inFront = false,
    );
    // a sheet closing may leave a request waiting that came while it was up
    comparisonSheet.addListener(_asked);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final preferences = Preferences.of(context);
    if (!identical(preferences, _preferences)) {
      _preferences?.removeListener(_sync);
      _preferences = preferences..addListener(_sync);
    }
    final auth = Auth.of(context);
    if (!identical(auth, _auth)) {
      _auth?.removeListener(_sync);
      _auth = auth..addListener(_sync);
    }
    final upsync = Upsync.of(context);
    if (!identical(upsync, _upsync)) {
      _upsync?.opened.removeListener(_sync);
      _upsync = upsync;
      upsync.opened.addListener(_sync);
    }
    final opening = OpeningReads.maybeOf(context);
    if (!identical(opening, _opening)) {
      _opening?.removeListener(_sync);
      _opening = opening?..addListener(_sync);
    }
    final keys = DeviceKeys.of(context);
    if (!identical(keys, _keys)) {
      _keys?.removeListener(_unsaved);
      _keys = keys..addListener(_unsaved);
    }
    final approval = keys.approval;
    if (!identical(approval, _approval)) {
      _approval?.removeListener(_asked);
      _approval = approval..addListener(_asked);
    }
    _sync();
  }

  @override
  void dispose() {
    _preferences?.removeListener(_sync);
    _auth?.removeListener(_sync);
    _upsync?.opened.removeListener(_sync);
    _opening?.removeListener(_sync);
    _approval?.removeListener(_asked);
    _keys?.removeListener(_unsaved);
    comparisonSheet.removeListener(_asked);
    _lifecycle.dispose();
    super.dispose();
  }

  void _sync() {
    final (preferences, auth) = (_preferences, _auth);
    if (preferences == null || auth == null || !preferences.isInitialized) return;
    final keys = DeviceKeys.of(context);
    final userId = keysRun(preferences, auth) ? auth.user?.id : null;
    switch ((userId, _running)) {
      case (null, null):
        return;
      case (null, String()):
        _running = null;
        keys.stop();
      // a launch's own reads go first (#676), told again once they are in;
      // meanwhile the keys run on what the device holds, which needs no
      // network, so what is sealed opens at once
      case (final String userId, _) when !(_opening?.settled ?? true):
        keys.openHere(userId);
        return;
      case (final String userId, _) when userId != _running || !_settled(keys.status):
        // again on every word from Auth, and as Upsync opens the leg, until the server has the
        // keys: the token, and the end of a replay, may come after the account
        _running = userId;
        unawaited(keys.start(userId));
      case (String(), _):
        return;
    }
  }

  /// Whether [status] needs no new start: published, or waiting on what a
  /// start can't change (a place on the account, or being asked to start over),
  /// which a resume and a change to the account's devices try again (#750).
  static bool _settled(DeviceKeysStatus status) {
    return switch (status) {
      .published || .waiting || .full || .removed => true,
      .off || .local || .failed => false,
    };
  }

  /// Shows a comparison another device asked for, once no sheet is up: one
  /// asked for while another sheet shows waits for it to close. One this
  /// device started is shown by the page that started it.
  ///
  /// A turn later, never inside a route closing.
  void _asked() => scheduleMicrotask(_show);

  void _show() {
    final approval = _approval;
    if (!mounted || approval == null) return;
    if (comparisonSheet.value case final String sheet) {
      // the sheet that is up shows it, or went on with it: closed, it isn't
      // shown again
      if (approval.value case CodeComparison(:final id, :final replaced) when id == sheet || replaced == sheet) {
        _shown = id;
      }
      return;
    }
    final (asked, person) = switch (approval.value) {
      CodeComparison(role: .responder, running: true, :final id, inPerson: true, :final String userId) => (
        id,
        personName(context, userId),
      ),
      CodeComparison(role: .responder, running: true, :final id) => (id, null),
      _ => (null, null),
    };
    final root = HeartRouter.maybeOf(context)?.rootContext;
    if (asked == null || asked == _shown || root == null || !root.mounted) return;
    _shown = asked;
    unawaited(showCodeComparison(root, approval, asked, person: person));
  }

  /// A turn later, as [_asked]: the keys speak from inside their own steps.
  void _unsaved() {
    if (_keys?.recoveryUnsaved ?? false) scheduleMicrotask(_showUnsaved);
  }

  void _showUnsaved() {
    final keys = _keys;
    final root = HeartRouter.maybeOf(context)?.rootContext;
    if (!mounted || keys == null || !keys.recoveryUnsaved || root == null || !root.mounted) return;
    unawaited(showUnsavedRecoveryKey(root, keys));
  }

  void _onReturn() {
    if (_running != null) unawaited(DeviceKeys.of(context).refresh());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

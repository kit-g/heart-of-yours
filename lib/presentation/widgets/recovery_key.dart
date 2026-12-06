import 'dart:async';

import 'package:flutter/services.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/navigation/router/router.dart' show HeartRouter;
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/feature_offer.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// What the recovery key's steps say when they don't happen (#764). A
/// failure never carries the key, so it is safe to word and to report.
String recoveryFailureWords(L l, RecoveryFailure reason) {
  return switch (reason) {
    .mistyped => l.recoveryKeyMistyped,
    .noBackup => l.recoveryKeyNoBackup,
    .wrongKey => l.recoveryKeyWrong,
    .newer => l.recoveryKeyNewer,
    .exists => l.recoveryKeyExists,
    .unreachable => l.recoveryKeyFailed,
  };
}

/// The dialog showing a key that hasn't been said to be saved, while one is
/// up, by the keys it shows the key of: asked for again meanwhile, it is the
/// same one.
final _showingUnsaved = Expando<Future<void>>();

/// Shows the recovery key this device made, until the person says they saved
/// it (#764): right after it is made, and again at the next launch if the app
/// went away first. Over whatever is on screen, from [root], so the page that
/// asked for the key going away costs nothing. Nothing when there is none.
Future<void> showUnsavedRecoveryKey(BuildContext root, DeviceKeys keys) {
  return _showingUnsaved[keys] ??= _showUnsaved(root, keys);
}

Future<void> _showUnsaved(BuildContext root, DeviceKeys keys) async {
  try {
    final recoveryKey = await keys.unsavedRecoveryKey();
    if (recoveryKey == null || !root.mounted) return;
    await showNewRecoveryKey(root, recoveryKey);
    // said: from here nothing shows it again
    await keys.recoveryKeySaved();
  } finally {
    _showingUnsaved[keys] = null;
  }
}

/// Shows [recoveryKey], made on this device: nothing holds it but the
/// account's devices, which stop showing it once the person says they saved
/// it. Closed only by saying so: a tap beside the dialog, or back, would
/// lose a key the person hasn't written down yet.
Future<void> showNewRecoveryKey(BuildContext context, String recoveryKey) {
  final l = L.of(context);
  return showBrandedDialog<void>(
    context,
    dismissible: false,
    title: Text(l.recoveryKeyNewTitle),
    scrollable: true,
    content: _NewKey(recoveryKey: recoveryKey),
    actionsPadding: const .fromLTRB(16, 0, 16, 8),
    actions: [
      Builder(
        builder: (context) => QuietButton(
          key: AppKeys.recoveryKeySaved,
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          child: Text(l.recoveryKeySaved),
        ),
      ),
    ],
  );
}

class _NewKey extends StatelessWidget {
  final String recoveryKey;

  const new({required this.recoveryKey});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final groups = recoveryKey.split('-');
    return Column(
      crossAxisAlignment: .start,
      mainAxisSize: .min,
      spacing: 12,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest,
            borderRadius: const .all(.circular(8)),
          ),
          child: Padding(
            padding: const .fromLTRB(12, 8, 4, 8),
            child: Row(
              crossAxisAlignment: .start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const .symmetric(vertical: 6),
                    // one thing to a screen reader, read a character at a
                    // time; to the eye, groups that wrap whole
                    child: Semantics(
                      key: AppKeys.recoveryKeyShown,
                      label: l.recoveryKey,
                      value: recoveryKey.split('').join(' '),
                      excludeSemantics: true,
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        children: [
                          for (final group in groups)
                            Text(
                              group,
                              style: textTheme.titleMedium?.copyWith(fontFamily: 'monospace', letterSpacing: 1.5),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: AppKeys.recoveryKeyCopy,
                  tooltip: l.recoveryKeyCopy,
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.maybeOf(context);
                    await Clipboard.setData(ClipboardData(text: recoveryKey));
                    messenger?.snack(l.copiedToClipboard);
                  },
                ),
              ],
            ),
          ),
        ),
        Text(l.recoveryKeyNewBody, style: textTheme.bodyMedium),
      ],
    );
  }
}

/// Asks for the recovery key on a device that doesn't hold it, and opens the
/// account's backup with it. A typo is said before anything is asked of the
/// server; what the server or the key says no to is said under the field.
/// Whether the backup opened.
Future<bool> showRecoveryKeyEntry(
  BuildContext context, {
  void Function(dynamic error, {dynamic stacktrace})? onError,
}) async {
  final l = L.of(context);
  final opened = await showBrandedDialog<bool>(
    context,
    title: Text(l.recoveryKeyEnterTitle),
    scrollable: true,
    content: _Entry(keys: DeviceKeys.of(context), onError: onError),
  );
  return opened ?? false;
}

class _Entry extends StatefulWidget {
  final DeviceKeys keys;
  final void Function(dynamic error, {dynamic stacktrace})? onError;

  const new({required this.keys, this.onError});

  @override
  State<_Entry> createState() => _EntryState();
}

class _EntryState extends State<_Entry> {
  final _typed = TextEditingController();

  /// What went wrong with the last try, until the field changes.
  final _failure = ValueNotifier<RecoveryFailure?>(null);
  final _busy = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _typed.addListener(_clear);
  }

  @override
  void dispose() {
    _typed
      ..removeListener(_clear)
      ..dispose();
    _failure.dispose();
    _busy.dispose();
    super.dispose();
  }

  void _clear() => _failure.value = null;

  Future<void> _restore() async {
    if (_busy.value || _typed.text.trim().isEmpty) return;
    // caught here, by its check characters: no round trip for a typo
    if (!DeviceKeys.isRecoveryKey(_typed.text)) {
      _failure.value = .mistyped;
      return;
    }
    _busy.value = true;
    try {
      await widget.keys.restoreFromRecovery(_typed.text);
      if (mounted) Navigator.of(context, rootNavigator: true).pop(true);
    } on RecoveryRefused catch (refused) {
      if (mounted) _failure.value = refused.reason;
    } catch (error, stacktrace) {
      widget.onError?.call(error, stacktrace: stacktrace);
      if (mounted) _failure.value = .unreachable;
    } finally {
      if (mounted) _busy.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_failure, _busy]),
      builder: (context, _) {
        final busy = _busy.value;
        // not while the backup is being opened: neither a tap beside the
        // dialog nor back leaves a restore running with nowhere to say how
        // it went
        return PopScope(
          canPop: !busy,
          child: Column(
            crossAxisAlignment: .stretch,
            mainAxisSize: .min,
            spacing: 8,
            children: [
              TextField(
                key: AppKeys.recoveryKeyField,
                controller: _typed,
                enabled: !busy,
                autofocus: true,
                minLines: 2,
                maxLines: 4,
                // a secret: nothing learns it, corrects it or suggests it
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: .visiblePassword,
                textCapitalization: .characters,
                textInputAction: .done,
                style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1.5),
                decoration: InputDecoration(
                  labelText: l.recoveryKey,
                  errorText: switch (_failure.value) {
                    final RecoveryFailure reason => recoveryFailureWords(l, reason),
                    null => null,
                  },
                  errorMaxLines: 3,
                ),
                onSubmitted: (_) => _restore(),
              ),
              OverflowBar(
                alignment: .end,
                overflowAlignment: .end,
                spacing: 8,
                children: [
                  QuietButton(
                    plain: true,
                    onPressed: busy ? null : () => Navigator.of(context, rootNavigator: true).pop(false),
                    child: Text(l.cancel),
                  ),
                  QuietButton(
                    key: AppKeys.recoveryKeyRestore,
                    onPressed: busy ? null : _restore,
                    child: Text(l.recoveryKeyRestore),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Makes a recovery key and shows it, or, with [replace], a new one in the
/// place of the one that stands. What stops it is said with a snack: nothing
/// is open yet to say it in. Whether a key was made.
Future<bool> makeRecoveryKey(
  BuildContext context, {
  required bool replace,
  void Function(dynamic error, {dynamic stacktrace})? onError,
}) async {
  final l = L.of(context);
  final keys = DeviceKeys.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  // taken now: the page that asked may be gone by the time the key is made,
  // and the key is shown all the same
  final root = HeartRouter.maybeOf(context)?.rootContext ?? Navigator.of(context, rootNavigator: true).context;
  try {
    await (replace ? keys.replaceRecoveryKey() : keys.setUpRecovery());
  } on RecoveryRefused catch (refused) {
    messenger?.snack(recoveryFailureWords(l, refused.reason));
    // it stands otherwise than this device thought: read again
    unawaited(_readAgain(keys));
    return false;
  } catch (error, stacktrace) {
    onError?.call(error, stacktrace: stacktrace);
    messenger?.snack(l.recoveryKeyFailed);
    return false;
  }
  // the device keeps it to show until the person says they saved it: if
  // nothing can show it now, the next launch does
  if (root.mounted) await showUnsavedRecoveryKey(root, keys);
  return true;
}

Future<void> _readAgain(DeviceKeys keys) async {
  try {
    await keys.readRecovery();
  } on RecoveryRefused {
    // not known: read again when Your devices opens
  }
}

/// The one offer of a recovery key (#764), once coaching messages are in
/// use: after the first message this device sends. Part of coaching's keys,
/// so there is no switch of its own: a yes sets the key up (or asks for it,
/// on a device of an account that already has one), a no or a dismissal gets
/// the single line saying where it lives, and it is never offered again.
Future<void> offerRecoveryKey(
  BuildContext context, {
  void Function(dynamic error, {dynamic stacktrace})? onError,
}) async {
  final preferences = Preferences.of(context);
  final keys = Provider.of<DeviceKeys?>(context, listen: false);
  if (keys == null || preferences.recoveryKeyOffered || keys.status != .published) return;
  // from what this device already knows: the account's backup is read for
  // this once at most, never with every message
  var status = keys.recovery;
  if (status == .unknown) {
    try {
      status = await keys.readRecovery();
    } on RecoveryRefused {
      // not known: asked after a later message
      return;
    }
  }
  switch (status) {
    case .off || .elsewhere:
      break;
    // it holds a key: there is nothing left to offer, now or later
    case .on || .exposed || .newer:
      preferences.markRecoveryKeyOffered();
      return;
    case .unknown:
      return;
  }
  if (!context.mounted || preferences.recoveryKeyOffered) return;
  final l = L.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final yes = await showModalBottomSheet<bool>(
    context: context,
    useRootNavigator: true,
    constraints: const BoxConstraints(maxWidth: dialogWidth),
    builder: (context) => SafeArea(
      child: Padding(
        padding: const .fromLTRB(16, 24, 16, 16),
        child: Column(
          mainAxisSize: .min,
          children: [
            FeatureOffer(
              key: AppKeys.recoveryOffer,
              acceptKey: AppKeys.recoveryOfferAccept,
              declineKey: AppKeys.recoveryOfferDecline,
              icon: Icons.key_rounded,
              title: l.recoveryOfferTitle,
              body: l.recoveryOfferBody,
              accept: switch (status) {
                .elsewhere => l.recoveryKeyEnter,
                .off || .on || .exposed || .newer || .unknown => l.recoveryKeySetUp,
              },
              onAnswer: (yes) => Navigator.of(context).pop(yes),
              // showing it is what spends it
              onShown: preferences.markRecoveryKeyOffered,
            ),
          ],
        ),
      ),
    ),
  );
  if (!(yes ?? false)) {
    messenger?.snack(l.recoveryOfferLater);
    return;
  }
  if (!context.mounted) return;
  switch (status) {
    case .elsewhere:
      if (await showRecoveryKeyEntry(context, onError: onError)) messenger?.snack(l.recoveryKeyRestored);
    case .off || .on || .exposed || .newer || .unknown:
      await makeRecoveryKey(context, replace: false, onError: onError);
  }
}

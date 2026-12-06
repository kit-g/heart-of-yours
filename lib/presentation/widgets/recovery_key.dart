import 'dart:async';

import 'package:flutter/services.dart';
import 'package:heart/core/utils/visual.dart';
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

/// Shows [recoveryKey], just made, the one time it is ever shown: nothing
/// holds it after this but the account's devices, which never show it again.
/// Closed only by saying it was saved: a tap beside the dialog, or back,
/// would lose a key the person hasn't written down yet.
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
        return Column(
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
                  onPressed: switch (busy) {
                    true => null,
                    false => () => Navigator.of(context, rootNavigator: true).pop(false),
                  },
                  child: Text(l.cancel),
                ),
                QuietButton(
                  key: AppKeys.recoveryKeyRestore,
                  onPressed: switch (busy) {
                    true => null,
                    false => _restore,
                  },
                  child: Text(l.recoveryKeyRestore),
                ),
              ],
            ),
          ],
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
  final String made;
  try {
    made = await switch (replace) {
      true => keys.replaceRecoveryKey(),
      false => keys.setUpRecovery(),
    };
  } on RecoveryRefused catch (refused) {
    messenger?.snack(recoveryFailureWords(l, refused.reason));
    // it stands otherwise than this device thought: read again
    unawaited(keys.readRecovery().then<void>((_) {}, onError: (_) {}));
    return false;
  } catch (error, stacktrace) {
    onError?.call(error, stacktrace: stacktrace);
    messenger?.snack(l.recoveryKeyFailed);
    return false;
  }
  // shown even if the page that asked is gone: the key exists now, and this
  // is the only time it can be seen
  if (context.mounted) await showNewRecoveryKey(context, made);
  return true;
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
  final RecoveryStatus status;
  try {
    status = await keys.readRecovery();
  } on RecoveryRefused {
    // not known: asked after a later message
    return;
  }
  final asks = switch (status) {
    .off || .elsewhere => true,
    // it has one, or nothing to say yet
    .on || .exposed || .unknown => false,
  };
  if (!asks || !context.mounted || preferences.recoveryKeyOffered) return;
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
                .off || .on || .exposed || .unknown => l.recoveryKeySetUp,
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
    case .off || .on || .exposed || .unknown:
      await makeRecoveryKey(context, replace: false, onError: onError);
  }
}

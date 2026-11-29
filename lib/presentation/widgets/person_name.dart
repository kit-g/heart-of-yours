import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:heart/core/env/sentry.dart';
import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/buttons.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:heart_models/heart_models.dart' show Connection;
import 'package:heart_state/heart_state.dart';
import 'package:material_ui/material_ui.dart';

/// Asks this person for their own name for the other one of [connectionId]
/// (#753): a coach's for a client, a student's for a coach. Only they read
/// it. Given, changed, or taken back.
///
/// [given] is the name they gave, to change: none for someone shown as they
/// go by in Heart. [removable] is whether taking it back would change what
/// shows (the server's `nameSetByYou`): a name that only an invitation gave
/// goes back to itself, so there is nothing to offer.
///
/// [onNamed] hears the connection as the server names it now, once it took
/// the change: for what holds the name besides [Coaching].
Future<void> renamePerson(
  BuildContext context, {
  required String connectionId,
  String? given,
  required bool removable,
  void Function(Connection named)? onNamed,
}) {
  final ThemeData(:colorScheme) = Theme.of(context);
  return showBrandedDialog(
    context,
    title: Text(L.of(context).coachingClientRename, textAlign: .center),
    icon: Icon(Icons.badge_outlined, color: colorScheme.onPrimaryContainer),
    // with the keyboard up on a short phone, the field and its three buttons
    // are taller than what is left: they scroll under the title
    scrollable: true,
    // the form owns its controller and the save: the dialog outlives the pop
    // by its exit animation, as the folder name dialog's does
    content: _PersonNameForm(connectionId: connectionId, given: given, removable: removable, onNamed: onNamed),
  );
}

class _PersonNameForm extends StatefulWidget {
  final String connectionId;
  final String? given;
  final bool removable;
  final void Function(Connection named)? onNamed;

  const new({required this.connectionId, required this.given, required this.removable, required this.onNamed});

  @override
  State<_PersonNameForm> createState() => _PersonNameFormState();
}

class _PersonNameFormState extends State<_PersonNameForm> {
  /// Their name as this person gave it, to change; empty for one they go by.
  late final _controller = TextEditingController(text: widget.given ?? '');

  /// What went wrong with the last save, cleared as the name changes.
  final _failed = ValueNotifier<String?>(null);

  final _saving = ValueNotifier(false);

  @override
  void dispose() {
    _controller.dispose();
    _failed.dispose();
    _saving.dispose();
    super.dispose();
  }

  String get _name => _controller.text.trim();

  /// Gives [name], or with null takes the name back.
  Future<void> _save(String? name) async {
    if (_saving.value) return;
    _saving.value = true;
    final coaching = Coaching.of(context);
    try {
      // its own statement: as an argument of the null-aware call it would
      // not run at all with nobody to tell
      final named = await coaching.name(widget.connectionId, name);
      widget.onNamed?.call(named);
      if (!mounted) return;
      // only the dialog itself: nothing closes it while it saves, but a pop
      // here must never take a page that opened over it. Under one, it is
      // left open and usable again, the name saved
      switch (ModalRoute.of(context)?.isCurrent ?? false) {
        case true:
          Navigator.of(context, rootNavigator: true).pop();
        case false:
          _saving.value = false;
      }
    } catch (error, stacktrace) {
      reportToSentry(error, stacktrace: stacktrace);
      if (!mounted) return;
      _saving.value = false;
      _failed.value = L.of(context).unknownError;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :textTheme) = Theme.of(context);
    final l = L.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_controller, _failed, _saving]),
      builder: (context, _) {
        final saving = _saving.value;
        // while a save is out, neither Cancel, the barrier nor Back closes it
        return PopScope(
          canPop: !saving,
          child: Column(
            mainAxisSize: .min,
            spacing: 8,
            children: [
              Padding(
                padding: const .symmetric(vertical: 8),
                child: TextField(
                  key: AppKeys.personNameField,
                  controller: _controller,
                  autofocus: true,
                  enabled: !saving,
                  // the server counts a name's length in code points
                  inputFormatters: [_atMost(_maxName)],
                  textCapitalization: .words,
                  decoration: InputDecoration(
                    hintText: l.coachingClientNameHint,
                    helperText: l.coachingClientNameOnlyYou,
                    helperMaxLines: 2,
                    errorText: _failed.value,
                    errorMaxLines: 2,
                  ),
                  onChanged: (_) => _failed.value = null,
                  onSubmitted: (_) {
                    // the keyboard's done key bypasses the disabled button
                    if (_name.isNotEmpty) _save(_name);
                  },
                ),
              ),
              // back to how they showed before this person named them
              if (widget.removable)
                Align(
                  alignment: .centerLeft,
                  child: QuietButton(
                    key: AppKeys.personNameRemove,
                    plain: true,
                    icon: Icons.backspace_outlined,
                    onPressed: saving ? null : () => _save(null),
                    child: Text(l.personNameRemove),
                  ),
                ),
              PrimaryButton.wide(
                backgroundColor: colorScheme.surfaceContainerHighest,
                onPressed: switch (saving) {
                  true => null,
                  false => () => Navigator.of(context, rootNavigator: true).pop(),
                },
                child: Center(child: Text(l.cancel)),
              ),
              PrimaryButton.wide(
                key: AppKeys.personNameSave,
                onPressed: switch (_name.isNotEmpty && !saving) {
                  true => () => _save(_name),
                  false => null,
                },
                // no style of its own: its colour would be the page's ink, which the
                // accent fill can't carry. The button gives its label the right one
                child: Center(child: Text(l.save)),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The longest name the server takes for a person, in code points.
const _maxName = 100;

/// Keeps what is typed to [max] code points, as the server counts them: an
/// edit past it is not taken.
TextInputFormatter _atMost(int max) {
  return TextInputFormatter.withFunction((old, value) {
    return switch (value.text.runes.length <= max) {
      true => value,
      false => old,
    };
  });
}

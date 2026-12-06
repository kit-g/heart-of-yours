import 'package:heart/presentation/widgets/buttons.dart';
import 'package:material_ui/material_ui.dart';

/// What an [InfoPlaque] is for, which is all that changes between them: the
/// colour of its glyph.
enum PlaqueKind {
  /// A plain note: how something works, who can read it.
  note,

  /// It asks for something, and its action is how: approve this device.
  ask,

  /// Something is wrong, and stays wrong until it is put right.
  wrong,
}

/// One thing a plaque offers, drawn quiet: the accent as text in a thin
/// outline, never a fill, so the page's own action stays the loud one.
class PlaqueAction {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Key? key;

  const new({required this.label, required this.onPressed, this.icon, this.key});
}

/// A page explaining itself (#786): a short explanation set into the page
/// on the design system's fill, with a glyph before it where one helps and
/// an action or two after it, at its bottom right.
///
/// A screen reader reads it as one thing, its actions after its words. It
/// takes the width it is given and no inset of its own: the page places it.
class InfoPlaque extends StatelessWidget {
  final String words;
  final IconData? icon;
  final PlaqueKind kind;
  final List<PlaqueAction> actions;

  /// In place of the actions while what they started runs.
  final bool busy;

  const new({
    super.key,
    required this.words,
    this.icon,
    this.kind = .note,
    this.actions = const [],
    this.busy = false,
  });

  static const _radius = BorderRadius.all(.circular(12));

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final glyph = switch (kind) {
      .note => colorScheme.onSurfaceVariant,
      .ask => colorScheme.primary,
      .wrong => colorScheme.error,
    };
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: DecoratedBox(
        // the fill: what the system sets into a page
        decoration: BoxDecoration(color: colorScheme.surfaceContainerHighest, borderRadius: _radius),
        child: Padding(
          padding: const .fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: .stretch,
            spacing: 6,
            children: [
              Row(
                crossAxisAlignment: .start,
                spacing: 12,
                children: [
                  if (icon case final IconData icon) ExcludeSemantics(child: Icon(icon, size: 20, color: glyph)),
                  Expanded(
                    child: Text(words, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurface)),
                  ),
                ],
              ),
              ...switch ((busy, actions.isEmpty)) {
                (true, _) => const [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Padding(
                      padding: .all(6),
                      child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  ),
                ],
                (false, true) => const <Widget>[],
                (false, false) => [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    // two that don't fit one row stack, each still at the end
                    child: Wrap(
                      alignment: .end,
                      spacing: 8,
                      children: [for (final each in actions) _Action(key: each.key, action: each)],
                    ),
                  ),
                ],
              },
            ],
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  final PlaqueAction action;

  const new({super.key, required this.action});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final ink = switch (action.onPressed) {
      null => colorScheme.onSurface.withValues(alpha: .38),
      _ => colorScheme.primary,
    };
    final label = Text(action.label, style: TextStyle(color: ink));
    return PrimaryButton.shrunk(
      backgroundColor: Colors.transparent,
      border: .all(color: ink),
      splashColor: ink.withValues(alpha: .12),
      margin: const .symmetric(horizontal: 12, vertical: 6),
      hitHeight: kMinInteractiveDimension,
      enableFeedback: false,
      onPressed: action.onPressed,
      child: switch (action.icon) {
        final IconData icon => Row(
          mainAxisSize: .min,
          spacing: 6,
          children: [
            Icon(icon, size: 18, color: ink),
            Flexible(child: label),
          ],
        ),
        null => label,
      },
    );
  }
}

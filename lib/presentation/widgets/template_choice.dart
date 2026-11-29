import 'package:heart_models/heart_models.dart';
import 'package:material_ui/material_ui.dart';

/// One template in a dialog that picks among them: its [name], and under it,
/// in one line, the names of its exercises. One that cannot be picked says
/// why in that line and is greyed: seen, and not taken for missing.
class TemplateChoice extends StatelessWidget {
  final Template template;

  /// What the template is called on screen: the caller's, since a template
  /// without a name is given a word for one.
  final String name;

  /// Why this one is not for picking, when it is not.
  final String? taken;

  final VoidCallback onTap;

  const new({super.key, required this.template, required this.name, required this.onTap, this.taken});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final (line, style) = switch (taken) {
      // a disabled tile greys its own lines
      final String reason => (reason, null),
      null => (
        template.map((exercise) => exercise.exercise.name).join(', '),
        textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
      ),
    };
    return ListTile(
      shape: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
      // a full tap target on its own: a template with no exercises has no
      // second line to make the row any taller
      minTileHeight: kMinInteractiveDimension,
      // a dialog's own 16 is outside it: 12 here keeps the row's ink off the
      // dialog's edge and the text near the title's line
      contentPadding: const .symmetric(horizontal: 12),
      enabled: taken == null,
      title: Text(name, maxLines: 1, overflow: .ellipsis),
      subtitle: switch (line) {
        '' => null,
        _ => Text(line, maxLines: 1, overflow: .ellipsis, style: style),
      },
      onTap: onTap,
    );
  }
}

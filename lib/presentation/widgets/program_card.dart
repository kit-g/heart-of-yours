import 'package:material_ui/material_ui.dart';

/// One program, wherever the app shows one as a thing to open: its glyph,
/// its name, a quiet line on where it stands, and the way in. Every screen
/// that lists a program builds this, so a program looks like itself on all
/// of them.
///
/// The week is [progress]'s to say, as a bar, never the name's or the
/// line's as words too.
class ProgramCard extends StatelessWidget {
  final String name;

  /// Where it stands, in a few words: "Paused", "Not following", who sent
  /// it. None says nothing.
  final String? status;

  /// How far along it is: a `ProgramWeeksBar`, for one with a length.
  final Widget? progress;

  /// What it holds beyond that, under the bar: each screen's own.
  final List<Widget> children;

  /// The one thing to do with it from here, in place of the way in's
  /// chevron.
  final Widget? action;

  /// Opens it; none where it is open already.
  final VoidCallback? onTap;

  /// Whether it is the one open beside a list of them.
  final bool selected;

  const new({
    super.key,
    required this.name,
    this.status,
    this.progress,
    this.children = const [],
    this.action,
    this.onTap,
    this.selected = false,
  });

  /// The glyph every program goes by.
  static const _glyph = Icons.event_repeat_rounded;

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final card = Card(
      margin: .zero,
      clipBehavior: .antiAlias,
      color: selected ? colorScheme.secondaryContainer : null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const .all(16),
          child: Column(
            crossAxisAlignment: .stretch,
            mainAxisSize: .min,
            spacing: 12,
            children: [
              Row(
                spacing: 12,
                children: [
                  const ExcludeSemantics(child: Icon(_glyph)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: .start,
                      spacing: 2,
                      children: [
                        // two lines before it is cut: a name is what tells them apart
                        Text(name, style: textTheme.titleMedium, maxLines: 2, overflow: .ellipsis),
                        if (status case final String status)
                          Text(status, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  ?switch ((action, onTap)) {
                    (final Widget action, _) => action,
                    (null, VoidCallback()) => const Icon(Icons.chevron_right_rounded),
                    (null, null) => null,
                  },
                ],
              ),
              ?progress,
              ...children,
            ],
          ),
        ),
      ),
    );
    // said, not only tinted
    return selected ? Semantics(selected: true, child: card) : card;
  }
}

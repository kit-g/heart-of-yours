import 'dart:math' as math;

import 'package:heart/core/utils/visual.dart';
import 'package:heart/presentation/widgets/keys.dart';
import 'package:heart_language/heart_language.dart';
import 'package:material_ui/material_ui.dart';

/// One action at the trailing end of a page's header: an icon button while
/// there is room for it, a line of [HeaderActions]' menu when there is not.
class HeaderAction {
  final Key? key;
  final Widget icon;

  /// The icon on the action's line in the menu, where [icon] cannot be
  /// built there: the menu is the navigator's, outside the page, so a glyph
  /// that reads the page's own state has none to read.
  final Widget? menuIcon;

  /// The button's tooltip, and its line in the menu: one copy for both.
  final String label;

  /// [anchor] is the button pressed, or the menu's button for an action
  /// picked from the menu: what a menu of the action's own hangs off. The
  /// navigator's overlay, where that button left the header meanwhile.
  final void Function(BuildContext anchor) onPressed;

  /// Which actions keep their place as the header narrows: the lowest stays
  /// longest.
  final int rank;

  /// Whether the icon carries a mark that asks for attention; the menu's
  /// button carries it for an action inside.
  final bool marked;

  const new({
    this.key,
    required this.icon,
    this.menuIcon,
    required this.label,
    required this.onPressed,
    required this.rank,
    this.marked = false,
  });
}

/// A header's trailing actions in the [width] it has for them (#826): all of
/// them as icon buttons when they fit, and otherwise as many as fit beside
/// one button whose menu holds the rest. Which stay is each action's
/// [HeaderAction.rank]; where they sit is the order given.
///
/// A header with a centred title has no way to tell its actions how far they
/// may run: the row takes what its buttons ask for, and they met the title.
/// See [headerActionsWidth].
class HeaderActions extends StatelessWidget {
  final List<HeaderAction> actions;
  final double width;

  const new({super.key, required this.actions, required this.width});

  /// A button's side: the smallest target a finger is given.
  static const _slot = kMinInteractiveDimension;

  @override
  Widget build(BuildContext context) {
    final slots = math.max(1, width ~/ _slot);
    final shown = switch (actions.length <= slots) {
      true => actions.toSet(),
      // one slot is the menu's
      false => ([...actions]..sort((a, b) => a.rank.compareTo(b.rank))).take(slots - 1).toSet(),
    };
    final rest = actions.where((action) => !shown.contains(action)).toList();

    return Row(
      mainAxisSize: .min,
      children: [
        // ahead of the buttons that stay, never after them: the button at
        // the far end is the same one with the menu there and without
        if (rest.isNotEmpty) _More(actions: rest),
        for (final action in actions.where(shown.contains))
          Builder(
            builder: (button) => IconButton(
              key: action.key,
              tooltip: action.label,
              icon: action.icon,
              onPressed: () => action.onPressed(button),
            ),
          ),
      ],
    );
  }
}

/// The room a header [extent] wide has for actions beside a centred title
/// [title] wide: half of what the title leaves. A button's own padding may
/// tuck under the title's end, as its glyph sits inside it.
double headerActionsWidth({required double extent, required double title}) {
  const padding = 8.0;
  return math.max(0, (extent - title) / 2 + padding);
}

class _More extends StatelessWidget {
  final List<HeaderAction> actions;

  const new({required this.actions});

  @override
  Widget build(BuildContext context) {
    final ThemeData(:colorScheme, :platform) = Theme.of(context);
    final icon = Icon(
      switch (platform) {
        .iOS || .macOS => Icons.more_horiz_rounded,
        _ => Icons.more_vert_rounded,
      },
    );
    return IconButton(
      key: AppKeys.headerMore,
      // a mark is a colour: what it stands for is said, in the words of the
      // action that carries it
      tooltip: [
        L.of(context).moreOptions,
        for (final action in actions)
          if (action.marked) action.label,
      ].join(', '),
      icon: switch (actions.any((action) => action.marked)) {
        true => Badge(smallSize: 8, backgroundColor: colorScheme.tertiary, child: icon),
        false => icon,
      },
      onPressed: () => _open(context),
    );
  }

  Future<void> _open(BuildContext context) async {
    // held from before the menu: the button may be gone by the time a line
    // is picked (a turned tablet gives its actions room), the navigator not
    final navigator = Navigator.of(context).overlay?.context;
    final (:position, :constraints) = menuEndingUnder(context, width: 260);
    final picked = await showMenu<HeaderAction>(
      context: context,
      position: position,
      constraints: constraints,
      items: [
        for (final action in actions)
          PopupMenuItem<HeaderAction>(
            key: action.key,
            value: action,
            child: Row(
              spacing: 12,
              children: [
                // the label says it: the glyph is not read out a second time
                ExcludeSemantics(child: action.menuIcon ?? action.icon),
                Expanded(child: Text(action.label)),
              ],
            ),
          ),
      ],
    );
    // once the menu has closed: an action may open a menu of its own
    if (picked == null) return;
    final anchor = context.mounted ? context : navigator;
    if (anchor == null || !anchor.mounted) return;
    picked.onPressed(anchor);
  }
}

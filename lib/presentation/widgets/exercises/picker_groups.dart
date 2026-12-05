part of 'exercises.dart';

/// Picks how the picker groups the library (#620): a menu of the groupings,
/// the one in force checked, hanging off [anchor] — Settings' row, or a
/// picker's own [PickerGroupingButton]. [showLibraryOptions] carries the same
/// choices inline (#710). One choice for every place the picker appears; the
/// others follow it.
///
/// [headed] says what the choices are, over them: for an anchor that is a
/// glyph, where Settings' row has its title beside it. [onPicked] hears of a
/// grouping picked, whichever.
Future<void> showPickerGroupingMenu(BuildContext anchor, {bool headed = false, VoidCallback? onPicked}) async {
  const width = 200.0;
  final l = L.of(anchor);
  final shown = ShownPickerGrouping.of(Preferences.of(anchor));
  final (:position, :constraints) = menuEndingUnder(anchor, width: width);
  final picked = await showMenu<PickerGrouping>(
    context: anchor,
    position: position,
    constraints: constraints,
    items: [
      if (headed) MenuHeading(l.settingsPickerGrouping),
      ...shown.items(l, (each) => each),
    ],
  );
  if (!anchor.mounted) return;
  if (picked case final PickerGrouping picked) {
    shown.apply(Preferences.of(anchor), picked);
    onPicked?.call();
  }
}

/// What a list of the library's ⋯ answers with, for whoever shows it to act
/// on. A grouping is not one: the menu stores it itself.
enum LibraryOption { newExercise, showArchived }

/// A list of the library's ⋯, hanging off [button]: a new exercise, how the
/// library and every picker group (#620), and the archive where [archive] is
/// offered. The groupings are in the menu itself, the one in force checked,
/// so the choice is made where the button is (#710).
///
/// One menu for the Exercises tab and for the picker a workout adds from
/// (#827), so what one offers the other does. Answers with what is left for
/// the caller to do; a grouping picked is stored here, and [onGrouped] hears
/// of it.
///
/// [trailing] is whether [button] ends its header. One that does keeps its
/// menu left of its own edge, narrower if it must ([menuEndingUnder]): past
/// it is the next pane. One with other controls after it keeps the menu's
/// width instead ([menuWideUnder]).
Future<LibraryOption?> showLibraryOptions(
  BuildContext button, {
  bool archive = false,
  bool trailing = true,
  Key? newExerciseKey,
  VoidCallback? onGrouped,
}) async {
  final l = L.of(button);
  final shown = ShownPickerGrouping.of(Preferences.of(button));
  final (:position, :constraints) = switch (trailing) {
    true => menuEndingUnder(button, width: optionsMenuWidth),
    false => menuWideUnder(button, width: optionsMenuWidth),
  };
  final picked = await showMenu<Object>(
    context: button,
    position: position,
    constraints: constraints,
    items: [
      optionItem<Object>(
        LibraryOption.newExercise,
        key: newExerciseKey,
        icon: Icons.add_circle_outline_rounded,
        title: l.newExercise,
      ),
      const PopupMenuDivider(),
      MenuHeading(l.settingsPickerGrouping),
      ...shown.items<Object>(l, (each) => each),
      if (archive) ...[
        const PopupMenuDivider(),
        optionItem<Object>(LibraryOption.showArchived, icon: Icons.archive_outlined, title: l.showArchived),
      ],
    ],
  );
  if (!button.mounted) return null;
  switch (picked) {
    case final PickerGrouping grouping:
      shown.apply(Preferences.of(button), grouping);
      onGrouped?.call();
      return null;
    case final LibraryOption option:
      return option;
    default:
      return null;
  }
}

/// The ⋯ that opens [showLibraryOptions]: the Exercises tab's, and the same
/// button in the picker a workout adds from (#827).
class LibraryOptionsButton extends StatelessWidget {
  final VoidCallback onNewExercise;

  /// Opens the archive; null where it is not offered.
  final VoidCallback? onShowArchived;
  final VoidCallback? onGrouped;
  final bool trailing;
  final Key? newExerciseKey;

  const new({
    super.key,
    required this.onNewExercise,
    this.onShowArchived,
    this.onGrouped,
    this.trailing = true,
    this.newExerciseKey,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: L.of(context).exerciseOptions,
      // the button's own context: the menu hangs off it
      onPressed: () async {
        final picked = await showLibraryOptions(
          context,
          archive: onShowArchived != null,
          trailing: trailing,
          newExerciseKey: newExerciseKey,
          onGrouped: onGrouped,
        );
        switch (picked) {
          case .newExercise:
            onNewExercise();
          case .showArchived:
            onShowArchived?.call();
          case null:
            break;
        }
      },
      icon: Icon(
        switch (Theme.of(context).platform) {
          .iOS || .macOS => Icons.more_horiz_rounded,
          .android || .fuchsia || .linux || .windows => Icons.more_vert_rounded,
        },
      ),
    );
  }
}

/// How the library is grouped, from a picker with nothing else to offer
/// (#827): the groupings' menu, on a button in the picker's own header. With
/// the Exercises tab switched off (#608) and its options gone with it, a
/// picker is the only list of exercises on screen, and Settings a long way to
/// go to group it.
class PickerGroupingButton extends StatelessWidget {
  final double iconSize;

  /// Hears of a grouping picked.
  final VoidCallback? onPicked;

  const new({super.key, this.iconSize = 20, this.onPicked});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: L.of(context).settingsPickerGrouping,
      // a tap target whatever the header's density (docs/a11y.md)
      constraints: const .new(minWidth: 44, minHeight: 44),
      padding: .zero,
      // the button's own context: the menu hangs off it
      onPressed: () => showPickerGroupingMenu(context, headed: true, onPicked: onPicked),
      icon: Icon(Icons.segment_rounded, size: iconSize),
    );
  }
}

/// The grouping a menu of the groupings showed when it opened, and what was
/// stored behind it then: Settings' menu and the library's options share
/// both the items and the rule for a pick.
final class ShownPickerGrouping {
  /// The one checked.
  final PickerGrouping grouping;

  /// What was stored when the menu opened; null when nothing was.
  final ScreenChoiceRecord? stored;

  new of(Preferences preferences)
    : grouping = preferences.pickerGrouping,
      stored = preferences.screenChoices[ScreenChoice.pickerGrouping];

  /// The groupings as checked items, [grouping] checked, each answering with
  /// [value] of itself.
  List<CheckedPopupMenuItem<T>> items<T>(L l, T Function(PickerGrouping) value) {
    return [
      for (final each in PickerGrouping.values)
        CheckedPopupMenuItem<T>(
          value: value(each),
          checked: each == grouping,
          child: Text(each.label(l)),
        ),
    ];
  }

  /// Stores [picked] when it is a choice over what the menu showed.
  ///
  /// Another grouping than the checked one always is. The checked one is only
  /// while nothing has been stored since the menu opened: a grouping sync
  /// adopted from another device while the menu was up is newer than what the
  /// user saw, and tapping the checked one must not overwrite it. Otherwise
  /// it goes through too — a newer app's grouping reads as None and shows
  /// None checked, and picking None over it is a choice, which
  /// [Preferences.setPickerGrouping] tells apart from what is stored already.
  void apply(Preferences preferences, PickerGrouping picked) {
    final changedSince = preferences.screenChoices[ScreenChoice.pickerGrouping] != stored;
    if (picked == grouping && changedSince) return;
    preferences.setPickerGrouping(picked);
  }
}

/// One group of a grouped picker: its heading, pinned while its exercises
/// scroll under it, and the exercises when it is open. Folded until opened,
/// and remembered either way on this device.
///
/// A fold and an unfold are shown: the exercises come out from under the
/// heading and go back into it ([SliverReveal]), and the heading's tint
/// comes and goes with them. A group already open when the picker is built
/// is simply there.
class _ExerciseGroupSliver extends StatefulWidget {
  final ExerciseGroup group;
  final int count;
  final bool open;

  /// Whose thumbnail the heading wears (#711): [representativeOf] the group.
  final Exercise? picture;
  final Color? backgroundColor;

  /// Whether the heading stands clear of the page's edges
  /// ([ExerciseItem.rounded]).
  final bool rounded;
  final Widget list;

  const new({
    super.key,
    required this.group,
    required this.count,
    required this.open,
    this.picture,
    this.backgroundColor,
    this.rounded = false,
    required this.list,
  });

  /// The least a heading is, whatever its text: the picture, as tall as a
  /// row's, with the padding a row gives it.
  static const _minHeight = 56.0;

  /// How much of the accent an open heading's fill carries over the picker's
  /// own. Without it an open heading read as one more row of the exercises
  /// under it (#711). Folded ones keep the plain fill: a screen of them tinted
  /// ran together into one slab, and with nothing under them there is no row
  /// to tell them from.
  static const _tint = .08;

  /// The heading's padding above and below its one line.
  static const _verticalPadding = 8.0;

  /// How long a fold or an unfold takes: the chevron's turn, a little longer
  /// for the distance the rows travel.
  static const _foldTime = Duration(milliseconds: 220);

  @override
  State<_ExerciseGroupSliver> createState() => _ExerciseGroupSliverState();
}

class _ExerciseGroupSliverState extends State<_ExerciseGroupSliver> with SingleTickerProviderStateMixin {
  /// How far open the group is. It starts where the group stands: only a
  /// change made while it is on screen is shown.
  late final _fold = AnimationController(
    vsync: this,
    duration: _ExerciseGroupSliver._foldTime,
    value: widget.open ? 1 : 0,
  );
  late final _eased = CurvedAnimation(parent: _fold, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);

  /// Whether the exercises are in the list at all: while open, and while
  /// they fold away.
  late final _present = ValueNotifier(widget.open);

  @override
  void initState() {
    super.initState();
    _fold.addStatusListener(_onFold);
  }

  @override
  void didUpdateWidget(_ExerciseGroupSliver old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    if (widget.open) _present.value = true;
    // shown at once where nothing would be seen moving: less motion asked
    // for, or a picker off screen, whose ticker is muted and would only start
    // the fold when the user came back to it
    final still = lessMotion(context) || !TickerMode.valuesOf(context).enabled;
    switch ((widget.open, still)) {
      case (final open, true):
        _fold.value = open ? 1 : 0;
      case (true, false):
        _fold.forward();
      case (false, false):
        _fold.reverse();
    }
  }

  void _onFold(AnimationStatus status) {
    if (status == .dismissed) _present.value = false;
  }

  @override
  void dispose() {
    _eased.dispose();
    _fold.dispose();
    _present.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    // measured, not fixed: at the largest text sizes one line of the heading
    // is taller than a tap target, and a fixed extent clipped it
    final line = lineExtent(textTheme.titleSmall, MediaQuery.textScalerOf(context));
    final fill = widget.backgroundColor ?? colorScheme.surface;

    return SliverMainAxisGroup(
      slivers: [
        SliverPersistentHeader(
          pinned: true,
          delegate: FixedHeightHeaderDelegate(
            height: math.max(_ExerciseGroupSliver._minHeight, line + 2 * _ExerciseGroupSliver._verticalPadding),
            // the delegate's own fill is the picker's: the tint is drawn over
            // it, so it can come and go with the fold
            backgroundColor: fill,
            padding: .zero,
            child: AnimatedBuilder(
              animation: _eased,
              // blended rather than translucent: rows scroll under a pinned
              // heading, and must not show through it
              builder: (context, child) => DecoratedBox(
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    colorScheme.primary.withValues(alpha: _ExerciseGroupSliver._tint * _eased.value),
                    fill,
                  ),
                  borderRadius: widget.rounded ? ExerciseItem.corners : null,
                ),
                child: child,
              ),
              child: _GroupHeading(
                group: widget.group,
                count: widget.count,
                open: widget.open,
                picture: widget.picture,
                rounded: widget.rounded,
              ),
            ),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: _present,
          builder: (context, present, _) => switch (present) {
            true => SliverReveal(factor: _eased, sliver: widget.list),
            false => const SliverToBoxAdapter(child: SizedBox.shrink()),
          },
        ),
      ],
    );
  }
}

class _GroupHeading extends StatelessWidget {
  final ExerciseGroup group;
  final int count;
  final bool open;
  final Exercise? picture;
  final bool rounded;

  const new({required this.group, required this.count, required this.open, this.picture, this.rounded = false});

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ThemeData(:textTheme, :colorScheme) = Theme.of(context);
    final label = group.label(l);

    void toggle() {
      // folding from a pinned heading would leave the list where it was —
      // somewhere in the groups below — and the heading gone from under the
      // finger; the list goes back to where the group starts
      if (open) _revealStart(context);
      Preferences.of(context).togglePickerGroup(group.id);
    }

    // The state goes out as copy rather than as the `expanded` flag: the flag
    // is announced in the platform's words, where it is announced at all, and
    // a heading that says it is folded has to say so in the app's language.
    return Semantics(
      container: true,
      header: true,
      button: true,
      label: l.pickerGroupHeading(label, count),
      value: open ? l.pickerGroupExpanded : l.pickerGroupCollapsed,
      onTapHint: open ? l.pickerGroupCollapse : l.pickerGroupExpand,
      onTap: toggle,
      excludeSemantics: true,
      // the header's fill is opaque: without a surface of its own the ripple
      // and the focus highlight would be painted under it
      child: Material(
        type: .transparency,
        child: InkWell(
          onTap: toggle,
          borderRadius: rounded ? ExerciseItem.corners : null,
          child: Padding(
            padding: const .symmetric(horizontal: 16),
            child: Row(
              spacing: 8,
              children: [
                if (picture case final Exercise picture) ExerciseBadge(exercise: picture),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: textTheme.titleSmall,
                  ),
                ),
                Text(
                  '$count',
                  style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
                AnimatedRotation(
                  turns: open ? 0 : -0.25,
                  duration: lessMotion(context) ? Duration.zero : _ExerciseGroupSliver._foldTime,
                  child: Icon(Icons.expand_more_rounded, color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Scrolls back to where the group around [context] starts, just under the
  /// headers pinned above it, when the list is past that point — the heading
  /// is pinned then. The group's own constraints say how far: what of it has
  /// scrolled off the top, and what the pinned headers cover. Nothing above
  /// the group changes when it folds, so the offset measured now holds after.
  static void _revealStart(BuildContext context) {
    final group = context.findAncestorRenderObjectOfType<RenderSliverMainAxisGroup>();
    final position = Scrollable.maybeOf(context)?.position;
    if (group == null || position == null) return;
    final SliverConstraints(:scrollOffset, :overlap) = group.constraints;
    final start = math.max(0.0, position.pixels - scrollOffset - overlap);
    if (start < position.pixels) position.jumpTo(start);
  }
}

/// Fades the list in when the grouping in force changes (#711) — between
/// grouped and ungrouped, from one grouping to another, or into a search,
/// which lists by match whatever the grouping — instead of snapping to the
/// new layout. With reduced motion it snaps, as everything else does.
///
/// A fade in rather than a cross-fade: two whole lists of slivers cannot sit
/// on top of each other in one scroll view, and the old one going at once
/// reads as the list rearranging itself rather than flickering.
class _GroupingTransition extends StatefulWidget {
  final PickerGrouping grouping;
  final Widget child;

  const new({required this.grouping, required this.child});

  @override
  State<_GroupingTransition> createState() => _GroupingTransitionState();
}

class _GroupingTransitionState extends State<_GroupingTransition> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    value: 1,
  );
  late final _opacity = CurvedAnimation(parent: _controller, curve: Curves.easeOut);

  @override
  void didUpdateWidget(covariant _GroupingTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.grouping == oldWidget.grouping) return;
    switch (lessMotion(context)) {
      case true:
        _controller.value = 1;
      case false:
        _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // the list stays in the semantics tree while it fades in: a reader's
    // focus is not dropped on every change of grouping
    return SliverFadeTransition(opacity: _opacity, alwaysIncludeSemantics: true, sliver: widget.child);
  }
}

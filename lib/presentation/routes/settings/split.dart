part of 'settings.dart';

/// The list's width beside its page (#897): a phone's, so the rows read as
/// they do on one.
const _listWidth = 360.0;

/// Narrowest a page beside the list may be. Every settings page is capped
/// near [readableWidth], so less than this squeezes the page itself.
const _detailMinWidth = 480.0;

/// Where Settings becomes a list beside its page: the list, its divider and
/// the narrowest page. An 11" iPad in landscape clears it; in portrait, and an
/// Android tablet below Material's expanded width, Settings stays one column.
const _splitWidth = _listWidth + 1 + _detailMinWidth;

/// The rows of Settings that open a page, which the list marks while their
/// page is beside it (#897). Appearance, Units and Health are pages only
/// there: in one column their controls sit in the list itself.
enum SettingsRow {
  appearance,
  units,
  health,
  importData,
  exportData,
  account,
  developerApi,
  yourDevices,
  features,
  people,
  notifications,
  restTimers,
  whatsNew,
}

/// Settings and the page it shows (#897).
///
/// The page is [detail], the navigator its routes are built in. With room for
/// both, the list sits beside it marking [selected], like the iOS Settings
/// app and Material's list-detail; without, the navigator is all there is, as
/// on a phone. Measured, not asked of the window: inside a tab's pane the
/// window says nothing about the room Settings has.
class SettingsFrame extends StatelessWidget {
  final Widget detail;

  /// The list, built only while it has room beside [detail].
  final Widget Function(BuildContext context) list;

  /// Out of Settings, to where it was opened from: what Back does on the page
  /// beside the list, whose own stack is at its root.
  final VoidCallback onLeave;

  const new({super.key, required this.detail, required this.list, required this.onLeave});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final split = constraints.maxWidth >= _splitWidth;
        return _SplitScope(
          split: split,
          onLeave: onLeave,
          child: switch (split) {
            true => Row(
              crossAxisAlignment: .stretch,
              children: [
                SizedBox(width: _listWidth, child: list(context)),
                const VerticalDivider(width: 1),
                Expanded(child: LogoStripeContinued(child: detail)),
              ],
            ),
            false => detail,
          },
        );
      },
    );
  }
}

/// Whether Settings is showing its list beside a page, for the pages under it.
class _SplitScope extends InheritedWidget {
  final bool split;
  final VoidCallback onLeave;

  const new({required this.split, required this.onLeave, required super.child});

  static _SplitScope? _of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_SplitScope>();

  @override
  bool updateShouldNotify(_SplitScope oldWidget) => split != oldWidget.split;
}

/// Whether the list is beside the page [context] is in.
bool _split(BuildContext context) => _SplitScope._of(context)?.split ?? false;

/// Settings' own root: the list, or with the list beside it already, the
/// first row's page, so the pane never opens empty.
class const SettingsRoot({super.key, required final Widget list, required final Widget first}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return switch (_split(context)) {
      true => SettingsPane(child: first),
      false => list,
    };
  }
}

/// A row's page, which beside the list is the root of the pane's own stack.
///
/// There it has no back arrow, and Back leaves Settings rather than going to
/// another row's page: on Android it pops what was opened from the page, then
/// leaves (#897), and never just unmarks the row. In one column it is a page
/// pushed over the list, as always.
class const SettingsPane({super.key, required final Widget child}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scope = _SplitScope._of(context);
    final root = scope?.split ?? false;
    // the same shape either way, so turning the device keeps the page's state
    return _PaneRootScope(
      root: root,
      child: PopScope(
        canPop: !root,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) scope?.onLeave();
        },
        child: child,
      ),
    );
  }
}

class _PaneRootScope extends InheritedWidget {
  final bool root;

  const new({required this.root, required super.child});

  @override
  bool updateShouldNotify(_PaneRootScope oldWidget) => root != oldWidget.root;
}

/// Whether a settings page's app bar offers a way back: not while it is the
/// root of the pane beside the list, where back is out of Settings.
bool _impliesBack(BuildContext context) =>
    !(context.dependOnInheritedWidgetOfExactType<_PaneRootScope>()?.root ?? false);

/// Brings the marked row into view whenever the mark moves (#897): a link to
/// What's new or Your devices lands with its row below the list's first
/// screen, and a mark nobody can see says nothing.
///
/// The list keeps changing length as it first comes in (rows that wait on the
/// account, the device, the health store), so the row is brought back into
/// view each time it does, until the person scrolls the list themselves.
class _RevealMarked extends StatefulWidget {
  final SettingsRow? marked;
  final Widget child;

  const new({required this.child, this.marked});

  @override
  State<_RevealMarked> createState() => _RevealMarkedState();
}

class _RevealMarkedState extends State<_RevealMarked> {
  /// Whether the mark still wants showing: until the list is scrolled by
  /// anything but this.
  var _pending = true;

  /// While this is scrolling the list, so its own scroll doesn't count.
  var _revealing = false;

  /// The list's length and window when last seen: a change in either is the
  /// list settling, and the mark may have moved out of view with it.
  (double, double)? _extent;

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(_RevealMarked oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.marked != widget.marked) {
      _pending = true;
      _reveal();
    }
  }

  void _reveal() {
    if (widget.marked == null || !_pending) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pending) return;
      final row = _markedIn(context);
      if (row == null) return;
      _revealing = true;
      // past either edge, just far enough to show it; already shown, nowhere
      for (final policy in const <ScrollPositionAlignmentPolicy>[.keepVisibleAtEnd, .keepVisibleAtStart]) {
        Scrollable.ensureVisible(row, alignmentPolicy: policy);
      }
      _revealing = false;
    });
    // a callback alone waits for a frame something else asks for
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The selected row's element under [context], found by walking the list.
  static BuildContext? _markedIn(BuildContext context) {
    BuildContext? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget case ListTile(selected: true)) {
        found = element;
        return;
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // the list's own, not a strip of swatches inside it
        if (notification.depth != 0) return false;
        // scrolled by a hand, a wheel, focus or anyone else: the list is
        // theirs from here
        if (notification is ScrollUpdateNotification && !_revealing) _pending = false;
        return false;
      },
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth != 0) return false;
          final ScrollMetrics(:maxScrollExtent, :viewportDimension) = notification.metrics;
          final extent = (maxScrollExtent, viewportDimension);
          // only the list growing, shrinking or resizing, never its offset
          if (extent != _extent) {
            _extent = extent;
            _reveal();
          }
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

/// Rows capped and centred [inset] short of the page's edges, with ink to
/// match: a tap's highlight rounded at the card corner, never a square slab
/// stopping short of both edges. End to end, the rows keep square ink.
class const _InkInset({required final double inset, required final Widget child}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ListTileTheme.merge(shape: _rowShape(inset), child: child);
}

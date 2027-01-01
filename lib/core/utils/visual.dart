import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

/// How long a snack with an action stays up (#953): an Undo or a Retry went
/// by at the default 4 s before it was reached.
const actionSnackDuration = Duration(seconds: 8);

/// A passing confirmation, capped on a wide screen: see
/// [ScaffoldMessengerStateExtension.snack].
void snack(
  BuildContext context,
  String content, {
  SnackBarAction? action,
  Duration? duration,
}) {
  ScaffoldMessenger.of(context).snack(content, action: action, duration: duration);
}

extension ScaffoldMessengerStateExtension on ScaffoldMessengerState {
  /// [content] in a snack that times out, action or not; an Undo or a Retry
  /// passes [actionSnackDuration].
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> snack(
    String content, {
    SnackBarAction? action,
    Duration? duration,
  }) {
    return snackOf(Text(content), action: action, duration: duration);
  }

  /// [snack] around a widget of its own, for words that need more than text.
  ///
  /// Beside a navigation rail ([SnackRail]) the snack keeps off it; where
  /// the room left is wider than a dialog, as on a tablet, the snack is a
  /// dialog's width, centred on that room, rather than the whole window over
  /// the rail and every pane (#953). A phone keeps the theme's margins.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> snackOf(
    Widget content, {
    SnackBarAction? action,
    Duration? duration,
  }) {
    final margin = _snackMargin;
    return showSnackBar(
      SnackBar(
        content: content,
        action: action,
        margin: margin,
        // only a floating snack takes a margin, and a page with a theme of
        // its own (the gallery's) would otherwise draw it fixed
        behavior: switch (margin) {
          null => null,
          _ => .floating,
        },
        // an action flips SnackBar's `persist` default to true — the bar then
        // stays until tapped and blocks every queued snack behind it. Ours are
        // passing confirmations, so they always time out, action or not.
        persist: false,
        duration: duration ?? const Duration(seconds: 4),
      ),
    );
  }

  /// Where a snack floats: measured on the messenger, whose scaffold it
  /// floats over, not on the page that raised it (a pane of a two-pane
  /// layout says nothing of where the snack is drawn), less the rail beside
  /// it and the theme's margins. Null, the theme's margins, on a phone, or
  /// where the messenger is not laid out yet.
  EdgeInsetsGeometry? get _snackMargin {
    final width = switch (context.findRenderObject()) {
      RenderBox(hasSize: true, :final size) => size.width,
      _ => null,
    };
    if (width == null) return null;
    final inset = Theme.of(context).snackBarTheme.insetPadding ?? _materialSnackInset;
    final rail = _railWidth;
    final over = width - rail - inset.horizontal - dialogWidth;
    final extra = switch (over) {
      > 0 => over / 2,
      _ => 0.0,
    };
    if (rail == 0 && extra == 0) return null;
    return EdgeInsetsDirectional.fromSTEB(rail + inset.left + extra, inset.top, inset.right + extra, inset.bottom);
  }

  /// How wide the rail beside the snack is: nothing where there is none, or
  /// where a page over the rail's route hides it.
  double get _railWidth {
    return switch (_rails[this]) {
      final BuildContext rail when rail.mounted && (ModalRoute.isCurrentOf(rail) ?? true) => switch (rail
          .findRenderObject()) {
        RenderBox(hasSize: true, :final size) => size.width,
        _ => 0.0,
      },
      _ => 0.0,
    };
  }
}

/// A floating snack's margins where the theme gives none, as Material draws
/// them.
const _materialSnackInset = EdgeInsets.fromLTRB(15, 5, 15, 10);

/// The rail each messenger's snacks keep off: one at a time, as a window has.
final _rails = Expando<BuildContext>();

/// Marks [child] as the navigation rail along the start edge: every snack of
/// the messenger above it keeps off it, and is centred on what is beside it
/// (#953).
class SnackRail extends StatefulWidget {
  final Widget child;

  const new({super.key, required this.child});

  @override
  State<SnackRail> createState() => _SnackRailState();
}

class _SnackRailState extends State<SnackRail> {
  ScaffoldMessengerState? _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (identical(messenger, _messenger)) return;
    _forget();
    _messenger = messenger;
    if (messenger != null) _rails[messenger] = context;
  }

  /// Off its messenger, unless another rail has taken its place.
  void _forget() {
    if (_messenger case final ScaffoldMessengerState messenger when identical(_rails[messenger], context)) {
      _rails[messenger] = null;
    }
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void snackOnError(BuildContext context, dynamic error) {
  return switch (error) {
    ArgumentError(:var message) => snack(context, message.toString()),
    _ => snack(context, error.toString()),
  };
}

extension SnackOnError on BuildContext {
  FutureOr<Null> showSnackOnError(dynamic error) async {
    if (!mounted) return;
    snack(this, error.toString());
  }
}

mixin ShowsSnackOnError<T extends StatefulWidget> on State<T> {
  FutureOr<Null> showSnack(dynamic error) {
    return context.showSnackOnError(error);
  }
}

mixin LoadingState<T extends StatefulWidget> on State<T> {
  final loader = ValueNotifier<bool>(false);

  void startLoading() => loader.value = true;

  void stopLoading() => loader.value = false;

  bool get isLoading => loader.value;

  @override
  void dispose() {
    loader.dispose();
    super.dispose();
  }
}

mixin HasError<T extends StatefulWidget> on State<T> {
  final error = ValueNotifier<String?>(null);

  @override
  void dispose() {
    error.dispose();
    super.dispose();
  }
}

class FixedHeightHeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  final double height;
  final Color? backgroundColor;
  final BorderRadius borderRadius;
  final EdgeInsets padding;

  const new({
    required this.child,
    required this.height,
    this.backgroundColor,
    this.borderRadius = BorderRadius.zero,
    this.padding = const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4),
    this.maxTextScale,
  });

  /// A header drawn [height] tall around a line of [text], which grows by
  /// what that line grows at the reader's text size.
  ///
  /// Pinned at [height] flat, the line was cut top and bottom at the largest
  /// sizes (#769). The text follows the reader as far as [pinnedTextScale]
  /// and no further: the header is pinned, and what it takes the list under
  /// it never gets back.
  factory following(
    BuildContext context, {
    required Widget child,
    required double height,
    required TextStyle? text,
    Color? backgroundColor,
    BorderRadius borderRadius = .zero,
    EdgeInsets padding = const .symmetric(horizontal: 8.0, vertical: 4),
    double maxTextScale = pinnedTextScale,
  }) {
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: maxTextScale);
    return .new(
      height: height + math.max(0, lineExtent(text, scaler) - lineExtent(text, .noScaling)),
      backgroundColor: backgroundColor,
      borderRadius: borderRadius,
      padding: padding,
      maxTextScale: maxTextScale,
      child: child,
    );
  }

  /// As far as the text of a header that is [following] grows, unless it
  /// says otherwise.
  static const pinnedTextScale = 2.0;

  /// The largest text size [child] is drawn at; null is the reader's own.
  final double? maxTextScale;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Container(
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: borderRadius,
      ),
      child: Padding(
        padding: padding,
        child: SizedBox.expand(
          child: switch (maxTextScale) {
            final double most => MediaQuery.withClampedTextScaling(maxScaleFactor: most, child: child),
            null => child,
          },
        ),
      ),
    );
  }

  @override
  double get maxExtent => height;

  @override
  double get minExtent => height;

  @override
  bool shouldRebuild(covariant FixedHeightHeaderDelegate oldDelegate) {
    return height != oldDelegate.height ||
        backgroundColor != oldDelegate.backgroundColor ||
        maxTextScale != oldDelegate.maxTextScale ||
        child != oldDelegate.child;
  }
}

/// Widest a dialog gets before it stops growing with the screen.
///
/// A dialog should read as a panel sitting on top of the app. Left unbounded it
/// takes whatever the screen offers — on an iPad that meant an 825pt card with
/// 5pt of margin either side, which looks like a broken page rather than a
/// dialog. No phone is this wide, so nothing changes there.
const dialogWidth = 560.0;

/// Keeps the seven-column calendar at phone proportions even on tablets: History's
/// calendar view (#609) centres itself in whatever is wider.
const calendarWidth = 400.0;

/// The house dialog: a title, a body and buttons on one margin.
///
/// [actionsPadding] is for buttons that bring space of their own, as a pair
/// of [QuietButton]s does with the band that takes their taps.
Future<T?> showBrandedDialog<T>(
  BuildContext context, {
  required Widget title,
  Widget? content,
  Widget? icon,
  List<Widget>? actions,
  EdgeInsetsGeometry padding = const .only(left: 16, right: 16, bottom: 12),
  EdgeInsets actionsPadding = const .fromLTRB(16, 0, 16, 16),
  bool scrollable = false,
  bool dismissible = true,
}) {
  return showDialog<T>(
    context: context,
    // one that must be answered also stays through a back gesture
    barrierDismissible: dismissible,
    builder: (context) {
      // read inside the builder, so a theme change under an open dialog — a
      // system dark-mode flip, a preset switch — repaints the title with it
      // rather than leaving it in the colours it opened under
      final ThemeData(:textTheme) = Theme.of(context);
      final titleStyle = textTheme.titleMedium;
      // the dialog narrows the title's and the body's side padding as text
      // grows, and leaves the buttons' alone: they follow here, so the three
      // stay on one margin at any text size
      final size = titleStyle?.fontSize ?? 16;
      final grown = (MediaQuery.textScalerOf(context).scale(size) / size).clamp(1.0, 2.0);
      final narrowed = 1 - (grown - 1) * 2 / 3;
      final dialog = AlertDialog(
        shape: const RoundedRectangleBorder(borderRadius: .all(.circular(8))),
        contentPadding: padding,
        // one margin for the title, the body and the buttons: the dialog's
        // own defaults put each on a different one. An icon above brings its
        // own space over the title
        titlePadding: switch (icon) {
          null => const .fromLTRB(16, 20, 16, 12),
          _ => const .fromLTRB(16, 0, 16, 12),
        },
        actionsPadding: actionsPadding.copyWith(
          left: actionsPadding.left * narrowed,
          right: actionsPadding.right * narrowed,
        ),
        icon: icon,
        title: title,
        titleTextStyle: titleStyle,
        // An AlertDialog is as wide as its widest part, so content that wants
        // to expand — a picker, a list — dragged the whole dialog out to the
        // screen edge.
        content: switch (content) {
          null => null,
          Widget c => ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: dialogWidth),
            child: c,
          ),
        },
        actions: actions,
        // content that can outgrow a short screen, or a large text size,
        // scrolls under the title rather than overflowing it
        scrollable: scrollable,
      );
      return switch (dismissible) {
        true => dialog,
        false => PopScope(canPop: false, child: dialog),
      };
    },
  );
}

class BottomMenuAction {
  final String title;
  final Widget? icon;
  final VoidCallback? onPressed;
  final bool isDestructive;

  const new({
    required this.title,
    this.icon,
    this.onPressed,
    this.isDestructive = false,
  });
}

Future<T?> showBottomMenu<T>(BuildContext context, List<BottomMenuAction> actions) {
  final ThemeData(:cupertinoOverrideTheme, :brightness, :colorScheme, :textTheme, :platform) = Theme.of(context);
  switch (platform) {
    case .iOS:
    case .macOS:
      return showCupertinoModalPopup<T>(
        useRootNavigator: false,
        context: context,
        builder: (context) => CupertinoTheme(
          data: CupertinoThemeData(
            brightness: brightness,
            primaryColor: colorScheme.primary,
            textTheme: CupertinoTextThemeData(
              primaryColor: colorScheme.primary,
              textStyle: textTheme.titleLarge,
              actionTextStyle: textTheme.titleLarge?.copyWith(color: colorScheme.primary),
            ),
          ),
          child: CupertinoActionSheet(
            actions: actions.map(
              (action) {
                return CupertinoActionSheetAction(
                  onPressed: action.onPressed ?? () {},
                  isDestructiveAction: action.isDestructive,
                  child: Text(action.title),
                );
              },
            ).toList(),
          ),
        ),
      );
    case .linux:
    case .windows:
    case .android:
    case .fuchsia:
      return showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        builder: (context) => Wrap(
          children: [
            Column(
              children: [
                const SizedBox(height: 8),
                ...actions.map(
                  (action) {
                    return ListTile(
                      onTap: action.onPressed,
                      leading: action.icon,
                      title: Text(
                        action.title,
                        style: TextStyle(
                          color: action.isDestructive ? Theme.of(context).colorScheme.error : null,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      );
  }
}

extension SectionHeaderStyle on ThemeData {
  /// The face of a list's section names: History's months, the exercise
  /// picker's Recent and All exercises. Set in capitals by the caller.
  TextStyle? get sectionHeader {
    return textTheme.labelLarge?.copyWith(
      color: colorScheme.primary,
      fontWeight: .bold,
    );
  }
}

/// Where a menu opens under whatever [context] belongs to, as wide as it.
/// Where a menu opens at a point, as a long press's: [at] in global terms,
/// against the overlay the menu is laid out in.
RelativeRect menuAt(BuildContext context, Offset at) {
  final overlay = Overlay.of(context).context.findRenderObject();
  if (overlay is! RenderBox) return RelativeRect.fill;
  return RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size);
}

/// Measured against the navigator's overlay, as [menuUnderValue] is.
RelativeRect menuUnder(BuildContext context) {
  final box = context.findRenderObject();
  final overlay = Navigator.of(context).overlay?.context.findRenderObject();
  if (box is! RenderBox || overlay is! RenderBox) return RelativeRect.fill;
  final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  return RelativeRect.fromRect(rect.bottomLeft & Size(rect.width, 0), Offset.zero & overlay.size);
}

/// Pops [route] while it is the one on top of its navigator, and only then;
/// says whether it did. Closed meanwhile by the person, or covered by
/// something they opened since, popping would close whatever is there
/// instead; and the first route has nothing under it to show, so it is
/// never popped (a caller with somewhere else to go goes there).
bool popIfCurrent<T>(Route<T>? route, [T? result]) {
  final navigator = route?.navigator;
  if (route == null || navigator == null || !route.isCurrent || !navigator.canPop()) return false;
  navigator.pop(result);
  return true;
}

/// Where an anchored menu hangs, and how wide it is: the two go to
/// [showMenu] together, as `position` and `constraints`, since a position
/// worked out for one width puts a menu of another somewhere else.
typedef MenuPlacement = ({RelativeRect position, BoxConstraints constraints});

/// Where a menu opens off a trailing value: under it, its right edge on the
/// value's. `Position.position()` hangs a menu off a widget's *left* edge,
/// which is right for a leading button and wrong for a trailing value, where
/// the menu then runs past the column.
///
/// Measured against the navigator's overlay, not the window: `showMenu` lays
/// the menu out in that overlay, and inside the two-pane shell the overlay
/// starts after the rail, so a window offset lands the menu a rail's width to
/// the right of the value.
MenuPlacement menuUnderValue(BuildContext context, GlobalKey key, {required double width}) {
  return switch (key.currentContext) {
    BuildContext value => menuEndingUnder(value, width: width),
    null => (position: RelativeRect.fill, constraints: .tightFor(width: width)),
  };
}

/// [menuUnderValue] for the widget [context] belongs to: a menu under it, its
/// right edge on the widget's — for a trailing button that has its own
/// context to hand and no key.
///
/// [width] wide where there is room for it, and otherwise as wide as the room
/// left of the widget: from the overlay's start, short of the popup's own 8pt
/// margin and the safe area it keeps clear of. Any wider, the popup could not
/// end under the widget and would start at the margin and run right past it
/// — at the 600pt breakpoint, out of the master pane and over the detail.
MenuPlacement menuEndingUnder(BuildContext context, {required double width}) {
  final box = context.findRenderObject();
  final overlay = Navigator.of(context).overlay?.context;
  final overlayBox = overlay?.findRenderObject();
  if (box is! RenderBox || overlay == null || overlayBox is! RenderBox) {
    return (position: RelativeRect.fill, constraints: .tightFor(width: width));
  }
  final Offset(:dx, :dy) = box.localToGlobal(Offset.zero, ancestor: overlayBox);
  final Size(width: w, height: h) = box.size;
  final inset = MediaQuery.maybePaddingOf(overlay)?.left ?? 0;
  final fitted = math.max(0.0, math.min(width, dx + w - 8 - inset));
  return (
    position: RelativeRect.fromLTRB(dx + w - fitted, dy + h, overlayBox.size.width - (dx + w), dy + h),
    constraints: .tightFor(width: fitted),
  );
}

/// [menuEndingUnder] for a button with others after it: a menu under the
/// widget [context] belongs to, its right edge on the widget's where there is
/// room for [width] to its left, and moved right past that edge where there
/// is not. It keeps its width: a button in the middle of a header has a
/// screen to its right, where a trailing one has a pane's edge, and a menu
/// squeezed into what is left of it breaks its labels mid-word (#827).
MenuPlacement menuWideUnder(BuildContext context, {required double width}) {
  final box = context.findRenderObject();
  final overlay = Navigator.of(context).overlay?.context;
  final overlayBox = overlay?.findRenderObject();
  if (box is! RenderBox || overlay == null || overlayBox is! RenderBox) {
    return (position: RelativeRect.fill, constraints: .tightFor(width: width));
  }
  final Offset(:dx, :dy) = box.localToGlobal(Offset.zero, ancestor: overlayBox);
  final Size(width: w, height: h) = box.size;
  final insets = MediaQuery.maybePaddingOf(overlay) ?? EdgeInsets.zero;
  // the popup's own 8pt margin, inside the safe area
  final start = insets.left + 8;
  final end = overlayBox.size.width - insets.right - 8;
  final fitted = math.max(0.0, math.min(width, end - start));
  final left = math.max(start, math.min(dx + w - fitted, end - fitted));
  return (
    position: RelativeRect.fromLTRB(left, dy + h, overlayBox.size.width - left - fitted, dy + h),
    constraints: .tightFor(width: fitted),
  );
}

/// Where a menu opens over [box]: its rect in the navigator's overlay, which
/// is where [showMenu] lays the menu out. The window's coordinates are not:
/// inside the two-pane shell the overlay starts after the rail (see
/// [menuUnderValue]).
RelativeRect menuOver(BuildContext context, RenderBox box) {
  final overlay = Navigator.of(context).overlay?.context.findRenderObject();
  if (overlay is! RenderBox) return RelativeRect.fill;
  return RelativeRect.fromRect(
    box.localToGlobal(Offset.zero, ancestor: overlay) & box.size,
    Offset.zero & overlay.size,
  );
}

/// Whether the user asked for less motion: Android's "Remove animations", or
/// iOS's Reduce Motion.
///
/// Those are two flags, and `MediaQuery.disableAnimationsOf` alone reads only
/// the first. On iOS Reduce Motion arrives as `reduceMotion`, which never sets
/// `disableAnimations`. Every reveal, pulse and burst that checked only the
/// first went on moving for the iPhone and iPad users who asked it not to (#595).
/// Ask this, not either flag.
///
/// No `MediaQuery` above (a bare widget test) reads as no preference.
bool lessMotion(BuildContext context) {
  return (MediaQuery.maybeDisableAnimationsOf(context) ?? false) || (MediaQuery.maybeReduceMotionOf(context) ?? false);
}

/// One line of [style] at [scaler]'s size: what a row of text takes, for a
/// layout that has to know its extent before it lays the text out.
double lineExtent(TextStyle? style, TextScaler scaler) {
  return scaler.scale(style?.fontSize ?? 14) * (style?.height ?? 1.4);
}

/// How wide [text] lays out on one line where [context] is, as a `Text`
/// there draws it: the ambient style merged with [style], bold when the
/// platform asks for bold text, at [textScaler] (the reader's by default).
/// Measuring at the plain weight undercounts: bold digits run 5–8% wider in
/// some presets' faces.
double lineWidth(BuildContext context, String text, {TextStyle? style, TextScaler? textScaler}) {
  final bold = MediaQuery.boldTextOf(context);
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style.merge(style).merge(bold ? const TextStyle(fontWeight: .bold) : null),
    ),
    textDirection: Directionality.of(context),
    textScaler: textScaler ?? MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}
